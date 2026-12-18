// Removes the respawns from the replays of Copium entries, so they play back
// as the run without the time lost to respawning.
//
// Everything of this feature lives in this folder. Hooks outside it:
// - Main() (Main.as) calls RespawnStrip::Start().
// - LoadGhost (Replays.as) loads RespawnStrip::ReplayToLoad(entry).
//
// A background coroutine edits the replays of the Copium entries: a replay
// saved for the Copium entry itself is edited in place; a replay shared with
// the normal run gets an edited copy "...-NoRespawn" next to it.
// Edited replays cannot be validated: their recorded inputs are removed and
// their header is marked as not validable.

[Setting name="Remove respawns from Copium replays" description="Edit the replays of Copium entries so they play back without the respawns. The edited replays cannot be validated." category="Data"]
bool settingDataStripCopiumRespawns = true;

namespace LocalRecords::RespawnStrip
{

const uint CLASS_REPLAY = 0x03093000;
const uint CLASS_VEHICLE = 0x0A018000;  // CSceneVehicleVis
const uint CLASS_CLOCK = 0x2D001000;
const uint CLASS_NOTICES = 0x032CB000;

const int VEHICLE_SAMPLE_SIZE = 116;
const int CLOCK_SAMPLE_SIZE = 13;
const int SAMPLE_POSITION = 47;   // vec3
const int SAMPLE_RESPAWN_COUNTER = 43;  // high nibble, +1 per respawn
const int SAMPLE_RESPAWN_MARKER = 79;   // 2 bytes, set for 1 s after a respawn
const int CLOCK_TIME = 8;

const int NOTICE_CHECKPOINT = 80;
const int NOTICE_CHECKPOINT_TRIGGER = 53;

const float MAX_MATCH_DISTANCE = 5.0f;
const int MAX_LOST_DEVIATION = 100;  // ms per respawn, against MLFeed's value

void Start()
{
    startnew(Run);
}

dictionary g_Handled;   // replay names already handled (edited, skipped or failed)
dictionary g_LastSize;  // file sizes seen, to wait until a new replay is complete

void Run()
{
    while (true)
    {
        sleep(500);
        if (!settingDataStripCopiumRespawns)
            continue;
        array<LeaderboardEntry@> entries = {
            g_State.m_Leaderboard.m_FastestCopiumRun,
            g_State.m_Leaderboard.m_SessionFastestCopiumRun,
            g_State.m_Leaderboard.m_NewestCopiumRun
        };
        for (uint i = 0; i < entries.Length; ++i)
        {
            if (entries[i] !is null)
                Process(entries[i]);
        }
    }
}

void Process(LeaderboardEntry@ entry)
{
    if (entry.m_Type != LeaderboardEntryType::ScoreCopium || entry.m_NumberRespawns == 0 || entry.m_ReplayName == "")
        return;
    const string name = entry.m_ReplayName;
    if (g_Handled.Exists(name))
        return;
    const string source = ExistingReplayFile(name);
    if (source == "")
        return;

    // Wait until the game has finished writing the file.
    const int64 size = int64(IO::FileSize(source));
    int64 lastSize = -1;
    if (!g_LastSize.Get(name, lastSize) || lastSize != size)
    {
        g_LastSize.Set(name, size);
        return;
    }
    g_Handled.Set(name, true);

    if (IsStripped(source))
        return;
    const string target = OwnsReplay(entry) ? source : StrippedName(name) + ".Replay.Gbx";
    if (target != source && IO::FileExists(target))
        return;

    // The entry may change while this coroutine yields.
    const int time = entry.m_Time;
    const int timeNoRespawn = entry.m_TimeNoRespawn;
    const uint numberRespawns = entry.m_NumberRespawns;
    try
    {
        const uint64 start = Time::Now;
        MemoryBuffer@ file = ReadFile(source);
        MemoryBuffer@ result = Strip(file, time, timeNoRespawn, numberRespawns);
        WriteFile(target, result);
        LogDebug("Respawn removal: done in " + (Time::Now - start) + " ms: " + target);
    }
    catch
    {
        LogWarning("Respawn removal: failed (" + getExceptionInfo() + "): " + source);
    }
}

// The replay to load for an entry: for Copium entries the replay without the
// respawns, once it is ready.
string ReplayToLoad(const LeaderboardEntry &in entry)
{
    if (!settingDataStripCopiumRespawns || entry.m_Type != LeaderboardEntryType::ScoreCopium
        || entry.m_ReplayName == "" || OwnsReplay(entry))
        return entry.m_ReplayName;
    const string stripped = StrippedName(entry.m_ReplayName);
    if (IO::FileExists(stripped + ".Replay.Gbx"))
        return stripped;
    return entry.m_ReplayName;
}

// Whether the replay was saved for this entry (and not for the normal run).
bool OwnsReplay(const LeaderboardEntry &in entry)
{
    return entry.m_ReplayName.EndsWith("-(" + entry.m_Id + ")");
}

// The edited copy of a shared replay, without extension.
string StrippedName(const string &in replayName)
{
    string base = FileName(replayName);
    if (base.EndsWith(".Replay.Gbx"))
        base = base.SubStr(0, base.Length - 11);
    return base + "-NoRespawn";
}

string ExistingReplayFile(const string &in replayName)
{
    const string path = FileName(replayName);
    if (IO::FileExists(path + ".Replay.Gbx"))
        return path + ".Replay.Gbx";
    if (IO::FileExists(path))
        return path;
    return "";
}

// The game replaces characters not allowed in file names (such as the ':'
// in times) with '_' when saving a replay.
string FileName(const string &in replayName)
{
    const int sep = Math::Max(replayName.LastIndexOf("/"), replayName.LastIndexOf("\\"));
    string name = replayName.SubStr(sep + 1);
    const array<string> invalid = {":", "*", "?", "\"", "<", ">", "|"};
    for (uint i = 0; i < invalid.Length; ++i)
        name = name.Replace(invalid[i], "_");
    return replayName.SubStr(0, sep + 1) + name;
}

// Edited replays have no respawns in their header; a Copium run always has.
bool IsStripped(const string &in path)
{
    IO::File f(path, IO::FileMode::Read);
    MemoryBuffer@ mb = f.Read(Math::Min(f.Size(), uint64(65536)));
    f.Close();
    mb.Seek(0);
    return mb.ReadString(mb.GetSize()).Contains(" respawns=\"0\"");
}

// Removed stretches of the run, one per respawn, in the original timeline.
class Cuts
{
    array<int> m_Respawn;  // time of the first sample after the respawn
    array<int> m_Lost;     // race time lost to the respawn
    array<int> m_Cut;      // sample time removed
    array<int> m_Margin;   // extra samples dropped before the cut

    bool InCut(int t) const
    {
        for (uint i = 0; i < m_Respawn.Length; ++i)
            if (m_Respawn[i] - m_Cut[i] - m_Margin[i] <= t && t < m_Respawn[i])
                return true;
        return false;
    }

    // Race time: shifted by the time lost to earlier respawns.
    int Shift(int t) const
    {
        int shifted = t;
        for (uint i = 0; i < m_Respawn.Length; ++i)
            if (t >= m_Respawn[i])
                shifted -= m_Lost[i];
        return shifted;
    }

    // Sample time: shifted by the removed sample time.
    int ShiftSample(int t) const
    {
        int shifted = t;
        for (uint i = 0; i < m_Respawn.Length; ++i)
            if (t >= m_Respawn[i])
                shifted -= m_Cut[i];
        return shifted;
    }

    uint CountBefore(int t) const
    {
        uint n = 0;
        for (uint i = 0; i < m_Respawn.Length; ++i)
            if (t >= m_Respawn[i])
                n++;
        return n;
    }
}

// Returns the edited replay file. Only the part of the body after the
// embedded map is rewritten; the compressed bytes before it are copied.
MemoryBuffer@ Strip(MemoryBuffer@ file, int raceTime, int timeNoRespawn, uint numberRespawns)
{
    // --- File structure: header, then an LZO compressed body ---
    const int fileSize = int(file.GetSize());
    file.Seek(0);
    if (fileSize < 40)
        throw("file too small");
    array<uint8> head = ReadBytes(file, 17);
    if (head[0] != 0x47 || head[1] != 0x42 || head[2] != 0x58 || (ReadU32(head, 3) & 0xFFFF) != 6
        || head[5] != 0x42 || head[6] != 0x55 || head[7] != 0x43 || head[8] != 0x52)
        throw("not a version 6 compressed Gbx file");
    if (ReadU32(head, 9) != CLASS_REPLAY)
        throw("not a replay");
    const int headerSize = ReadI32(head, 13);
    array<uint8> header = ReadBytes(file, headerSize);
    array<uint8> sizes = ReadBytes(file, 16);
    const uint numNodes = ReadU32(sizes, 0);
    if (ReadU32(sizes, 4) != 0)
        throw("replay has external references");
    const int bodySize = ReadI32(sizes, 8);
    const int bodyCompressedSize = ReadI32(sizes, 12);
    const int bodyStart = 17 + headerSize + 16;
    if (bodyStart + bodyCompressedSize != fileSize)
        throw("unexpected data after body");

    LzoResult@ lzo = LzoDecompress(file, bodyCompressedSize, bodySize);
    if (ReadU32(lzo.m_Data, 0) != 0x03093002)
        throw("unexpected replay body");
    const int split = lzo.m_SplitOutput;
    const int ghostList = 8 + ReadI32(lzo.m_Data, 4) - split;
    array<uint8> body = Slice(lzo.m_Data, split, bodySize - split);

    // --- Ghost samples ---
    const array<uint8> recordPattern = {0x00, 0xF0, 0x11, 0x09, 0x00, 0xF0, 0x11, 0x09}; // class id + chunk id 0x0911F000
    Region@ region = GhostRegion(body, ghostList);
    const int rec = FindUnique(body, recordPattern, "ghost record", region.m_From, region.m_To) + 8;
    if (ReadU32(body, rec) != 11)
        throw("unsupported ghost record version " + ReadU32(body, rec));
    const int recSize = ReadI32(body, rec + 4);
    const int recCompressedSize = ReadI32(body, rec + 8);
    const int recEnd = rec + 12 + recCompressedSize;
    EntRecord record(ZlibDecompress(body, rec + 12, recSize));

    Ent@ vehicle = null;
    for (uint i = 0; i < record.m_Ents.Length; ++i)
    {
        Ent@ e = record.m_Ents[i];
        if (e.m_ClassId == CLASS_VEHICLE)
        {
            if (vehicle !is null)
                throw("more than one vehicle");
            if (e.m_SampleSize != VEHICLE_SAMPLE_SIZE)
                throw("unsupported vehicle sample size " + e.m_SampleSize);
            @vehicle = e;
        }
        else if (e.m_ClassId == CLASS_CLOCK)
        {
            if (e.m_Samples.Length > 0 && e.m_SampleSize != CLOCK_SAMPLE_SIZE)
                throw("unsupported clock sample size " + e.m_SampleSize);
        }
        else if (e.m_ClassId != CLASS_NOTICES)
        {
            throw("unknown entity " + Text::Format("%08x", e.m_ClassId));
        }
    }
    if (vehicle is null || vehicle.m_Samples.Length < 2)
        throw("no vehicle samples");

    Cuts@ cuts = FindCuts(vehicle, raceTime - timeNoRespawn, numberRespawns);

    RemoveRespawnMarkers(vehicle, cuts);
    for (uint i = 0; i < record.m_Ents.Length; ++i)
        ShiftEnt(record.m_Ents[i], cuts);
    record.m_End = cuts.Shift(record.m_End);
    for (uint i = 0; i < record.m_Bulk.Length; ++i)
        if (!cuts.InCut(record.m_Bulk[i].m_Time))
            record.m_Bulk[i].m_Time = cuts.Shift(record.m_Bulk[i].m_Time);

    array<uint8> newRecord = record.Serialize();
    array<uint8> newRecordCompressed = ZlibStore(newRecord);

    ByteWriter bw;
    bw.Bytes(body, 0, rec);
    bw.U32(11);
    bw.U32(newRecord.Length);
    bw.U32(newRecordCompressed.Length);
    bw.Bytes(newRecordCompressed);
    bw.Bytes(body, recEnd, int(body.Length) - recEnd);
    body = bw.m_Data;

    // The record is inside the skippable ghost chunk 0x03092000: fix its size.
    const int ghostSize = GhostChunk(body, ghostList, 0x03092000) - 4;
    WriteU32(body, ghostSize, ReadU32(body, ghostSize) + newRecordCompressed.Length - uint(recCompressedSize));

    // --- Ghost times ---
    const int newTime = cuts.Shift(raceTime);
    if (newTime != timeNoRespawn)
        throw("time mismatch after shift");

    int q = GhostChunk(body, ghostList, 0x03092005);
    if (ReadI32(body, q) != raceTime)
        throw("ghost race time " + ReadI32(body, q) + " differs from run time " + raceTime);
    WriteI32(body, q, newTime);

    WriteI32(body, GhostChunk(body, ghostList, 0x03092008), 0);  // respawn count

    q = GhostChunk(body, ghostList, 0x0309200B);  // checkpoint times
    const int numCps = ReadI32(body, q);
    array<int> oldCps;
    array<int> cps;
    for (int i = 0; i < numCps; ++i)
    {
        const int off = q + 4 + 8 * i;
        oldCps.InsertLast(ReadI32(body, off));
        cps.InsertLast(cuts.Shift(oldCps[i]));
        WriteI32(body, off, cps[i]);
    }
    if (numCps == 0 || oldCps[numCps - 1] != raceTime)
        throw("unexpected checkpoint list");

    q = GhostChunk(body, ghostList, 0x0309201B);  // race time and checkpoint splits
    if (int(ReadU32(body, q + 4) & 0xFFFF) != numCps || ReadI32(body, q + 10) != raceTime || ReadI32(body, q + 14) != oldCps[0])
        throw("unexpected checkpoint split layout");
    WriteI32(body, q + 10, newTime);
    for (int i = 0; i < numCps; ++i)
        WriteI32(body, q + 14 + 4 * i, i == 0 ? cps[0] : cps[i] - cps[i - 1]);

    q = GhostChunk(body, ghostList, 0x0309202B);  // race time and checkpoints
    if (ReadI32(body, q + 4) != raceTime || ReadI32(body, q + 20) != numCps)
        throw("unexpected checkpoint layout");
    WriteI32(body, q + 4, newTime);
    for (int i = 0; i < numCps; ++i)
        WriteI32(body, q + 24 + 8 * i, cuts.Shift(ReadI32(body, q + 24 + 8 * i)));

    // Remove the recorded inputs, so the replay cannot be validated.
    q = GhostChunk(body, ghostList, 0x0309201D) - 12;
    const int inputsEnd = q + 12 + ReadI32(body, q + 8);
    ByteWriter bw2;
    bw2.Bytes(body, 0, q);
    bw2.Bytes(body, inputsEnd, int(body.Length) - inputsEnd);
    body = bw2.m_Data;

    // --- Output: header, original compressed prefix, new tail ---
    array<uint8> newHeader = RewriteHeader(header, raceTime, newTime);
    array<uint8> tailStream = LzoLiteralTail(body);
    const int prefixSize = lzo.m_SplitInput;
    const int total = 13 + 4 + int(newHeader.Length) + 16 + prefixSize + int(tailStream.Length);

    MemoryBuffer result(total);
    result.Seek(0);
    for (int i = 0; i < 13; ++i)
        result.Write(head[i]);
    result.Write(uint(newHeader.Length));
    WriteBytes(result, newHeader);
    result.Write(numNodes);
    result.Write(uint(0));
    result.Write(uint(split + int(body.Length)));
    result.Write(uint(prefixSize + int(tailStream.Length)));

    const int prefixStart = int(result.GetPosition());
    if (prefixSize > 0)
    {
        file.Seek(bodyStart);
        MemoryBuffer@ prefix = file.ReadBuffer(prefixSize);
        prefix.Seek(0);
        result.WriteFromBuffer(prefix, prefixSize);
    }
    WriteBytes(result, tailStream);
    if (int(result.GetPosition()) != total)
        throw("unexpected output size");

    // Check that the prefix was copied from the right place.
    for (int i = 0; i < Math::Min(prefixSize, 64); ++i)
    {
        file.Seek(bodyStart + i);
        result.Seek(prefixStart + i);
        if (file.ReadUInt8() != result.ReadUInt8())
            throw("compressed prefix not copied correctly");
    }
    return result;
}

class Region
{
    int m_From;
    int m_To;
}

// The replay's own ghost: the first ghost of the ghost list (which follows
// the embedded map), up to the next ghost (e.g. one in a MediaTracker clip).
Region@ GhostRegion(const array<uint8> &in body, int ghostList)
{
    if (ghostList < 0 || ReadU32(body, ghostList) != 0x03093014 || ReadU32(body, ghostList + 8) != 1
        || ReadU32(body, ghostList + 16) != 0x03092000)
        throw("replay does not hold exactly one ghost");
    array<int> ghosts = FindAll(body, SkippableChunkPattern(0x03092000), ghostList, int(body.Length));
    Region r;
    r.m_From = ghostList;
    r.m_To = ghosts.Length > 1 ? ghosts[1] : int(body.Length);
    return r;
}

int GhostChunk(const array<uint8> &in body, int ghostList, uint chunkId)
{
    Region@ r = GhostRegion(body, ghostList);
    return FindSkippableChunk(body, chunkId, r.m_From, r.m_To);
}

Cuts@ FindCuts(Ent@ vehicle, int totalLost, uint numberRespawns)
{
    const uint n = vehicle.m_Samples.Length;
    array<vec3> pos(n);
    for (uint i = 0; i < n; ++i)
    {
        pos[i] = ReadVec3(vehicle.m_Samples[i], SAMPLE_POSITION);
        Work(64);
    }

    // A respawn increments the counter between two samples.
    array<uint> respawns;
    for (uint k = 1; k < n; ++k)
        if ((vehicle.m_Samples[k][SAMPLE_RESPAWN_COUNTER] >> 4) != (vehicle.m_Samples[k - 1][SAMPLE_RESPAWN_COUNTER] >> 4))
            respawns.InsertLast(k);
    if (respawns.Length != numberRespawns)
        throw("found " + respawns.Length + " respawns, expected " + numberRespawns);

    // The car reappears where it was earlier in the run; the time between then
    // and the respawn is what the respawn cost.
    Cuts cuts;
    int sumEstimates = 0;
    uint lo = 0;
    for (uint r = 0; r < respawns.Length; ++r)
    {
        const uint k = respawns[r];
        const vec3 p = pos[k];
        float bestDist = 1e9f;
        float bestTime = 0.0f;
        for (uint i = lo + 1; i < k; ++i)
        {
            const vec3 a = pos[i - 1];
            const vec3 ab = pos[i] - a;
            const float len2 = Math::Max(Math::Dot(ab, ab), 1e-9f);
            const float u = Math::Clamp(Math::Dot(p - a, ab) / len2, 0.0f, 1.0f);
            const float dist = Math::Distance(p, a + ab * u);
            Work(16);
            if (dist < bestDist)
            {
                bestDist = dist;
                bestTime = float(vehicle.m_Times[i - 1]) + u * float(vehicle.m_Times[i] - vehicle.m_Times[i - 1]);
            }
        }
        if (bestDist > MAX_MATCH_DISTANCE)
            throw("respawn at " + vehicle.m_Times[k] + " ms has no matching position");

        const int estimate = int(Math::Round(float(vehicle.m_Times[k]) - bestTime));
        const int period = vehicle.m_Times[k] - vehicle.m_Times[k - 1];
        cuts.m_Respawn.InsertLast(vehicle.m_Times[k]);
        cuts.m_Cut.InsertLast(estimate);
        cuts.m_Lost.InsertLast(estimate);
        // Drop the sample closer than half a period to the join instead of
        // leaving a tiny gap.
        cuts.m_Margin.InsertLast(period / 2);
        sumEstimates += estimate;
        lo = k;
    }

    // Race times follow MLFeed's time lost, which defines the Copium time.
    if (Math::Abs(sumEstimates - totalLost) > MAX_LOST_DEVIATION * int(respawns.Length))
        throw("estimated time lost " + sumEstimates + " ms, expected " + totalLost + " ms");
    cuts.m_Lost[cuts.m_Lost.Length - 1] += totalLost - sumEstimates;
    return cuts;
}

// Playback snaps instead of interpolating when the respawn counter changes or
// the respawn marker starts; neither may happen at a removed respawn.
void RemoveRespawnMarkers(Ent@ vehicle, const Cuts &in cuts)
{
    const uint n = vehicle.m_Samples.Length;
    for (uint r = 0; r < cuts.m_Respawn.Length; ++r)
    {
        const int k = vehicle.m_Times.Find(cuts.m_Respawn[r]);
        const uint8 m0 = vehicle.m_Samples[k - 1][SAMPLE_RESPAWN_MARKER];
        const uint8 m1 = vehicle.m_Samples[k - 1][SAMPLE_RESPAWN_MARKER + 1];
        for (uint i = uint(k); i < n; ++i)
        {
            array<uint8>@ s = vehicle.m_Samples[i];
            if (s[SAMPLE_RESPAWN_MARKER] == m0 && s[SAMPLE_RESPAWN_MARKER + 1] == m1)
                break;
            s[SAMPLE_RESPAWN_MARKER] = m0;
            s[SAMPLE_RESPAWN_MARKER + 1] = m1;
        }
    }

    for (uint i = 0; i < n; ++i)
    {
        Work(8);
        const uint removed = cuts.CountBefore(vehicle.m_Times[i]);
        if (removed == 0)
            continue;
        array<uint8>@ s = vehicle.m_Samples[i];
        const uint b = s[SAMPLE_RESPAWN_COUNTER];
        s[SAMPLE_RESPAWN_COUNTER] = uint8((b & 0x0F) | ((((b >> 4) - removed) & 0x0F) << 4));
    }
}

void ShiftEnt(Ent@ e, const Cuts &in cuts)
{
    // The notice entity is on the race clock, the others on the sample clock.
    const bool raceClock = e.m_ClassId == CLASS_NOTICES;

    for (int i = int(e.m_Samples.Length) - 1; i >= 0; --i)
    {
        const int t = e.m_Times[i];
        if (cuts.InCut(t))
        {
            e.RemoveSample(i);
            continue;
        }
        e.m_Times[i] = raceClock ? cuts.Shift(t) : cuts.ShiftSample(t);
        if (e.m_ClassId == CLASS_CLOCK)
            WriteI32(e.m_Samples[i], CLOCK_TIME, cuts.ShiftSample(ReadI32(e.m_Samples[i], CLOCK_TIME)));
    }

    for (int i = int(e.m_Notices.Length) - 1; i >= 0; --i)
    {
        Notice@ no = e.m_Notices[i];
        const bool checkpoint = no.m_Type == NOTICE_CHECKPOINT || no.m_Type == NOTICE_CHECKPOINT_TRIGGER;
        if (cuts.InCut(no.m_Time))
        {
            // Checkpoints taken before the respawn still count.
            if (!checkpoint)
                e.m_Notices.RemoveAt(i);
            continue;
        }
        no.m_Time = raceClock ? cuts.Shift(no.m_Time) : cuts.ShiftSample(no.m_Time);
    }

    if (raceClock)
    {
        for (uint i = 0; i < e.m_Notices.Length; ++i)
        {
            Notice@ no = e.m_Notices[i];
            if (no.m_Type != NOTICE_CHECKPOINT || no.m_Data.Length < 12)
                continue;
            for (int off = 4; off <= 8; off += 4)
            {
                const int v = ReadI32(no.m_Data, off);
                if (!cuts.InCut(v))
                    WriteI32(no.m_Data, off, cuts.Shift(v));
            }
        }
    }

    e.m_Begin = raceClock ? cuts.Shift(e.m_Begin) : cuts.ShiftSample(e.m_Begin);
    e.m_End = raceClock ? cuts.Shift(e.m_End) : cuts.ShiftSample(e.m_End);
}

array<uint8> RewriteHeader(const array<uint8> &in header, int oldTime, int newTime)
{
    const uint numChunks = ReadU32(header, 0);
    array<uint> ids;
    array<uint> flags;
    array<array<uint8>@> datas;
    int p = 4 + 8 * int(numChunks);
    for (uint i = 0; i < numChunks; ++i)
    {
        ids.InsertLast(ReadU32(header, 4 + 8 * i));
        const uint size = ReadU32(header, 8 + 8 * i);
        flags.InsertLast(size & 0x80000000);
        array<uint8> d = Slice(header, p, int(size & 0x7FFFFFFF));
        datas.InsertLast(d);
        p += int(size & 0x7FFFFFFF);
    }
    if (p != int(header.Length))
        throw("unexpected header layout");

    for (uint i = 0; i < numChunks; ++i)
    {
        array<uint8>@ d = datas[i];
        if (ids[i] == 0x03093000)
        {
            // version, lookback version, then map uid, collection and author
            // as lookback strings, then the race time
            int o = 8;
            for (int s = 0; s < 3; ++s)
            {
                const uint x = ReadU32(d, o);
                o += 4;
                if ((x & 0xC0000000) != 0 && (x & 0x3FFFFFFF) == 0)
                    o += 4 + ReadI32(d, o);
            }
            if (ReadI32(d, o) != oldTime)
                throw("unexpected replay header layout");
            WriteI32(d, o, newTime);
        }
        else if (ids[i] == 0x03093001)
        {
            string xml = BytesToString(d, 4, ReadI32(d, 0));
            xml = SetXmlAttribute(xml, "best", "" + newTime);
            xml = SetXmlAttribute(xml, "respawns", "0");
            xml = SetXmlAttribute(xml, "validable", "0");
            ByteWriter w;
            w.Data(StringToBytes(xml));
            array<uint8> nd = w.m_Data;
            @datas[i] = nd;
        }
    }

    ByteWriter w;
    w.U32(numChunks);
    for (uint i = 0; i < numChunks; ++i)
    {
        w.U32(ids[i]);
        w.U32(flags[i] | datas[i].Length);
    }
    for (uint i = 0; i < numChunks; ++i)
        w.Bytes(datas[i]);
    return w.m_Data;
}

string SetXmlAttribute(const string &in xml, const string &in name, const string &in value)
{
    const string key = " " + name + "=\"";
    const int i = xml.IndexOf(key);
    if (i < 0)
        throw("header attribute " + name + " not found");
    const int valueStart = i + key.Length;
    const int valueLength = xml.SubStr(valueStart).IndexOf("\"");
    if (valueLength < 0)
        throw("header attribute " + name + " not terminated");
    return xml.SubStr(0, valueStart) + value + xml.SubStr(valueStart + valueLength);
}

}
