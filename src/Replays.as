namespace LocalRecords
{

void SaveReplayIf(LeaderboardEntry &inout entry)
{
    if (entry.m_Rank <= settingDataSaveReplayPositions)
        SaveReplay(entry);

    if (settingDataSaveReplayCopium)
    {
        if (g_State.m_Leaderboard.m_FastestCopiumRun !is null && g_State.m_Leaderboard.m_NewestCopiumRun is g_State.m_Leaderboard.m_FastestCopiumRun)
            SaveReplay(g_State.m_Leaderboard.m_FastestCopiumRun);
    }
}

void SaveReplay(LeaderboardEntry &inout entry)
{
    CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
    if (playgroundScript is null)
        return;

    CSmScriptPlayer @playerScript = GetPlayerScript();

    CGameGhostScript @ghost = playgroundScript.Ghost_RetrieveFromPlayer(playerScript);
    CGameDataFileManagerScript @fileManager = cast<CGameDataFileManagerScript>(playgroundScript.DataFileMgr);

    string replayFilePath = GetReplayPath(entry);
    entry.m_ReplayName = replayFilePath;

    fileManager.Replay_Save(replayFilePath, GetApp().RootMap, ghost);
    LogDebug("Replay saved: " + replayFilePath);

    fileManager.Ghost_Release(ghost.Id);
}

MwId LoadGhost(const LeaderboardEntry &in entry)
{
    MwId ghostId;
    if(g_State.m_EntryIdToGhostId.Get("" + entry.m_Id, ghostId))
        return ghostId;

    CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
    CGameDataFileManagerScript @fileManager = cast<CGameDataFileManagerScript>(playgroundScript.DataFileMgr);

    // Respawn removal (src/respawn_strip): use entry.m_ReplayName to leave it out.
    CWebServicesTaskResult_GhostListScript@ ghostList = fileManager.Replay_Load(RespawnStrip::ReplayToLoad(entry));
    ghostId = playgroundScript.Ghost_Add(ghostList.Ghosts[0], true);

    g_State.m_ActiveGhosts.InsertLast("" + entry.m_Id);
    g_State.m_EntryIdToGhostId["" + entry.m_Id] = ghostId;

    return ghostId;
}

void UnloadGhost(const LeaderboardEntry &in entry)
{
    UnloadGhost("" + entry.m_Id);
}

void UnloadGhost(const string &in entryId)
{
    MwId ghostId;
    if(!g_State.m_EntryIdToGhostId.Get(entryId, ghostId))
        return;

    // Unloading the spectated ghost: stop spectating first. The ghost is
    // removed by the spectate loop once Trackmania has left spectator mode.
    if (g_State.m_ActiveReplay == entryId && g_SpectateEntryId == entryId)
    {
        StopSpectateGhost(entryId);
        return;
    }

    CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
    if (playgroundScript !is null)
        playgroundScript.Ghost_Remove(ghostId);

    g_State.m_EntryIdToGhostId.Delete("" + entryId);
    const int ghostIndex = g_State.m_ActiveGhosts.Find("" + entryId);
    if (ghostIndex != -1)
    {
        g_State.m_ActiveGhosts.RemoveAt(ghostIndex);
    }
}

void UnloadAllGhosts(const array<string> &in ghosts)
{
    for (uint i = 0; i < ghosts.Length; ++i)
        UnloadGhost(ghosts[i]);
}


void UnloadAllGhosts()
{
    const array<string> ghosts = g_State.m_EntryIdToGhostId.GetKeys();
    UnloadAllGhosts(ghosts);
}

// Spectating a saved replay piggybacks on Trackmania's own record spectating
// of the player's PB ghost: the game mode then handles spectator mode, ghost
// timing, its back button and respawning the car afterwards. We only point the
// camera at our ghost instead of the PB ghost while the mode is spectating.
string g_SpectateEntryId = "";     // entry of the spectated saved replay, "" if none
MwId g_SpectateGhostId;            // its ghost instance
bool g_SpectateStopRequested = false;
bool g_SpectateLoopRunning = false;

void SendSpectatePbEvent()
{
    // Same event as the record widget's spectate button; it toggles spectating
    MLHook::Queue_SH_SendCustomEvent("TMGame_Record_SpectateGhost", {g_State.m_PlayerWebServicesId});
}

void SpectateGhost(const LeaderboardEntry &in entry)
{
    if (entry.m_ReplayName == "")
        return;

    CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
    if (playgroundScript is null || playgroundScript.UIManager is null)
        return;
    if (g_State.m_PlayerWebServicesId == "")
    {
        LogWarning("Cannot spectate replay: player account id unknown");
        return;
    }
    // Still waiting for the previous spectate to end
    if (g_SpectateStopRequested)
        return;

    const string entryId = "" + entry.m_Id;

    // Is Trackmania already spectating the PB ghost (for us or by itself)?
    // Then sending the event again would toggle spectating off.
    const bool modeSpectatingPb = g_SpectateEntryId != ""
        || g_State.m_ActiveReplay == g_State.m_PlayerWebServicesId;

    // Switching from another saved replay: drop its ghost, keep spectating
    if (g_SpectateEntryId != "" && g_SpectateEntryId != entryId)
    {
        const string previousEntryId = g_SpectateEntryId;
        g_SpectateEntryId = "";
        g_State.m_ActiveReplay = "";
        UnloadGhost(previousEntryId);
    }

    MwId ghostId;
    if (!g_State.m_EntryIdToGhostId.Get(entryId, ghostId))
        ghostId = LoadGhost(entry);

    g_SpectateEntryId = entryId;
    g_SpectateGhostId = ghostId;
    g_State.m_ActiveReplay = entryId;
    // Used by the online replay stop detection in Update(); must not carry over
    g_State.m_TogglingGhost = false;

    if (!modeSpectatingPb)
        SendSpectatePbEvent();

    if (!g_SpectateLoopRunning)
        startnew(SpectateLoop);
}

void SpectateLoop()
{
    g_SpectateLoopRunning = true;

    // 1. Wait for Trackmania to enter spectator mode
    bool started = false;
    for (uint frame = 0; frame < 300; ++frame)
    {
        yield();
        CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
        if (playgroundScript is null || g_SpectateEntryId == "" || g_SpectateStopRequested)
            break;
        if (playgroundScript.UIManager.UIAll.ForceSpectator)
        {
            started = true;
            break;
        }
    }

    if (!started)
    {
        LogWarning("Trackmania did not start spectating. Spectating saved replays requires a personal best on this map.");
        FinishSpectate();
        return;
    }

    // 2. Keep the camera on our ghost until Trackmania leaves spectator mode,
    // either through its back button or our stop
    uint frame = 0;
    uint stopFrame = 0;
    bool restartedGhosts = false;
    while (true)
    {
        yield();
        ++frame;

        CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
        // Map left
        if (playgroundScript is null)
            break;
        auto @uiAll = playgroundScript.UIManager.UIAll;
        if (!uiAll.ForceSpectator)
            break;

        if (g_SpectateStopRequested)
        {
            // Waiting for Trackmania to process the stop event
            if (++stopFrame == 300)
            {
                LogWarning("Trackmania did not stop spectating");
                break;
            }
            continue;
        }

        // Released to another ghost spectated by Trackmania itself
        if (g_SpectateEntryId == "")
            break;

        if (playgroundScript.Ghost_IsVisible(g_SpectateGhostId))
        {
            // The mode targets the PB ghost; keep overriding it with ours
            uiAll.Spectator_SetForcedTarget_Ghost(g_SpectateGhostId);
        }
        else if (frame == 60 && !restartedGhosts)
        {
            // Fallback in case the mode did not start the ghosts
            playgroundScript.Ghosts_SetStartTime(playgroundScript.Now);
            restartedGhosts = true;
        }
    }

    FinishSpectate();
}

// Clears the spectate state and unloads the spectated ghost
void FinishSpectate()
{
    const string entryId = g_SpectateEntryId;
    g_SpectateEntryId = "";
    g_SpectateStopRequested = false;
    g_SpectateLoopRunning = false;
    if (g_State.m_ActiveReplay == entryId)
        g_State.m_ActiveReplay = "";
    if (entryId != "")
        UnloadGhost(entryId);
}

void StopSpectateGhost(const LeaderboardEntry &in entry)
{
    StopSpectateGhost("" + entry.m_Id);
}

void StopSpectateGhost(const string &in entryId)
{
    if (g_SpectateEntryId != entryId)
    {
        if (g_State.m_ActiveReplay == entryId)
            g_State.m_ActiveReplay = "";
        return;
    }
    if (g_SpectateStopRequested)
        return;

    // Toggle Trackmania's spectating off; it respawns the car. The spectate
    // loop unloads the ghost once spectator mode has ended.
    g_SpectateStopRequested = true;
    g_State.m_ActiveReplay = "";
    SendSpectatePbEvent();
}

// Trackmania's own leaderboard switched spectating to another ghost: stop
// overriding the camera and unload our ghost, but keep spectating
void ReleaseLocalSpectate(const string &in newActiveReplay)
{
    const string entryId = g_SpectateEntryId;
    g_SpectateEntryId = "";
    g_State.m_ActiveReplay = newActiveReplay;
    UnloadGhost(entryId);
}

// For plugin shutdown, where coroutines no longer run
void ExitSpectatorModeNow()
{
    if (g_SpectateEntryId == "")
        return;
    if (!g_SpectateStopRequested)
        SendSpectatePbEvent();
    g_SpectateEntryId = "";
    g_State.m_ActiveReplay = "";
}

// True while one of our saved replays (not an online ghost) is spectated
bool IsSpectatingLocalReplay()
{
    return g_SpectateEntryId != "";
}

string GetReplayPath(const LeaderboardEntry &in entry)
{
    string replayPath = IO::FromUserGameFolder("Replays/LocalRecords");
    if (!IO::FolderExists(replayPath))
        IO::CreateFolder(replayPath);

    
    string replayName = g_State.m_CurrentMapName + " - " + formatTimestamp(entry.m_TimeStamp) + "-" + (entry.m_Type == LeaderboardEntryType::ScoreCopium ? "Copium_" : "")  + Time::Format(entry.GetDisplayTime()) + "-(" + entry.m_Id + ")";

    return replayPath + "/" + replayName;
}


}
