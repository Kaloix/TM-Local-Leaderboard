namespace LocalRecords
{

void SaveReplayIf(LeaderboardEntry &inout entry)
{
    if (entry.m_Rank <= settingDataSaveReplayPositions)
        SaveReplay(entry);

    if (settingDataSaveReplayCopium)
    {
        if (entry.m_Id == g_State.m_Leaderboard.m_FastestCopiumRun.m_Id)
            SaveReplay(g_State.m_Leaderboard.m_FastestCopiumRun);
    }
}

void SaveReplay(LeaderboardEntry &inout entry)
{
    CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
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

    CWebServicesTaskResult_GhostListScript@ ghostList = fileManager.Replay_Load(entry.m_ReplayName);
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

    CSmArenaRulesMode @playgroundScript = GetPlaygroundScript();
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

void SpectateGhost(const LeaderboardEntry &in entry)
{
    if (entry.m_ReplayName == "")
        return;

    MwId ghostId;
    if (!g_State.m_EntryIdToGhostId.Get("" + entry.m_Id, ghostId))
        ghostId = LoadGhost(entry);

    auto @app = GetApp();
    auto @client = app.Network.ClientManiaAppPlayground;
    if (client is null)
        return;

    client.ClientUI.Spectator_SetForcedTarget_Ghost(ghostId);
    app.Network.PlaygroundClientScriptAPI.SetWantedSpectatorCameraType(CGamePlaygroundClientScriptAPI::ESpectatorCameraType::FollowForced);
    g_State.m_ActiveReplay = "" + entry.m_Id;
}

void StopSpectateGhost(const LeaderboardEntry &in entry)
{
    GetApp().Network.ClientManiaAppPlayground.ClientUI.Spectator_SetForcedTarget_Clear();
    UnloadGhost(entry);
    g_State.m_ActiveReplay = "";
}

string GetReplayPath(const LeaderboardEntry &in entry)
{
    string replayPath = IO::FromUserGameFolder("Replays/LocalRecords");
    if (!IO::FolderExists(replayPath))
        IO::CreateFolder(replayPath);

    
    string replayName = g_State.m_CurrentMapName + " - " + formatTimestamp(entry.m_TimeStamp) + "-" + (entry.m_Type == LeaderboardEntryType::ScoreCopium ? "Copium:" : "")  + Time::Format(entry.GetDisplayTime()) + "-(" + entry.m_Id + ")";

    return replayPath + "/" + replayName;
}


}
