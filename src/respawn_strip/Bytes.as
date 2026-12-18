// Byte helpers for editing Gbx files held in array<uint8>.
namespace LocalRecords::RespawnStrip
{

// Openplanet aborts a script that runs for a second without yielding, and
// byte loops are slow in AngelScript. Long loops report their progress with
// Work(), which yields whenever a few milliseconds have passed. Everything
// here must therefore run in a coroutine.
uint64 g_LastYield = 0;
int g_WorkSinceCheck = 0;

void Work(int units)
{
    g_WorkSinceCheck += units;
    if (g_WorkSinceCheck < 4096)
        return;
    g_WorkSinceCheck = 0;
    if (Time::Now - g_LastYield > 10)
    {
        yield();
        g_LastYield = Time::Now;
    }
}

uint ReadU32(const array<uint8> &in b, int o)
{
    return uint(b[o]) | (uint(b[o + 1]) << 8) | (uint(b[o + 2]) << 16) | (uint(b[o + 3]) << 24);
}

int ReadI32(const array<uint8> &in b, int o)
{
    return int(ReadU32(b, o));
}

void WriteU32(array<uint8> &inout b, int o, uint v)
{
    b[o] = uint8(v & 0xFF);
    b[o + 1] = uint8((v >> 8) & 0xFF);
    b[o + 2] = uint8((v >> 16) & 0xFF);
    b[o + 3] = uint8((v >> 24) & 0xFF);
}

void WriteI32(array<uint8> &inout b, int o, int v)
{
    WriteU32(b, o, uint(v));
}

MemoryBuffer g_FloatScratch(4);

float ReadFloat(const array<uint8> &in b, int o)
{
    uint bits = ReadU32(b, o);
    g_FloatScratch.Seek(0);
    g_FloatScratch.Write(bits);
    g_FloatScratch.Seek(0);
    return g_FloatScratch.ReadFloat();
}

vec3 ReadVec3(const array<uint8> &in b, int o)
{
    return vec3(ReadFloat(b, o), ReadFloat(b, o + 4), ReadFloat(b, o + 8));
}

// Copies len bytes of src starting at start to a new array.
array<uint8> Slice(const array<uint8> &in src, int start, int len)
{
    array<uint8> r;
    r.Resize(len);
    for (int i = 0; i < len; ++i)
    {
        r[i] = src[start + i];
        if ((i & 0xFFF) == 0xFFF)
            Work(4096);
    }
    return r;
}

// Offsets of all occurrences of pat in b[from, to).
array<int> FindAll(const array<uint8> &in b, const array<uint8> &in pat, int from, int to)
{
    array<int> hits;
    const int n = to - int(pat.Length);
    const uint8 first = pat[0];
    for (int i = from; i <= n; ++i)
    {
        if (((i - from) & 0xFFF) == 0xFFF)
            Work(4096);
        if (b[i] != first)
            continue;
        bool match = true;
        for (uint j = 1; j < pat.Length; ++j)
        {
            if (b[i + j] != pat[j])
            {
                match = false;
                break;
            }
        }
        if (match)
            hits.InsertLast(i);
    }
    return hits;
}

array<uint8> U32Bytes(uint v)
{
    array<uint8> r = {0, 0, 0, 0};
    WriteU32(r, 0, v);
    return r;
}

// Offset of the unique occurrence of pat in b[from, to); throws if missing or ambiguous.
int FindUnique(const array<uint8> &in b, const array<uint8> &in pat, const string &in what, int from, int to)
{
    array<int> hits = FindAll(b, pat, from, to);
    if (hits.Length != 1)
        throw("expected exactly one " + what + ", found " + hits.Length);
    return hits[0];
}

array<uint8> SkippableChunkPattern(uint chunkId)
{
    array<uint8> pat = U32Bytes(chunkId);
    pat.InsertLast(0x50); pat.InsertLast(0x49); pat.InsertLast(0x4B); pat.InsertLast(0x53); // "PIKS"
    return pat;
}

// Offset of the data of a skippable chunk in b[from, to) (after its id,
// "PIKS" and size).
int FindSkippableChunk(const array<uint8> &in b, uint chunkId, int from, int to)
{
    return FindUnique(b, SkippableChunkPattern(chunkId), "chunk " + Text::Format("%08x", chunkId), from, to) + 12;
}

class ByteWriter
{
    array<uint8> m_Data;

    void U8(uint v)
    {
        m_Data.InsertLast(uint8(v & 0xFF));
    }

    void U32(uint v)
    {
        U8(v); U8(v >> 8); U8(v >> 16); U8(v >> 24);
    }

    void I32(int v)
    {
        U32(uint(v));
    }

    void Bytes(const array<uint8> &in src, int start, int len)
    {
        const int base = int(m_Data.Length);
        m_Data.Resize(base + len);
        for (int i = 0; i < len; ++i)
        {
            m_Data[base + i] = src[start + i];
            if ((i & 0xFFF) == 0xFFF)
                Work(4096);
        }
    }

    void Bytes(const array<uint8> &in src)
    {
        Bytes(src, 0, int(src.Length));
    }

    // Length-prefixed buffer, as Gbx stores data blocks and strings.
    void Data(const array<uint8> &in src)
    {
        U32(src.Length);
        Bytes(src);
    }
}

MemoryBuffer@ ReadFile(const string &in path)
{
    IO::File f(path, IO::FileMode::Read);
    MemoryBuffer@ mb = f.Read(f.Size());
    f.Close();
    mb.Seek(0);
    return mb;
}

void WriteFile(const string &in path, MemoryBuffer@ mb)
{
    mb.Seek(0);
    IO::File f(path, IO::FileMode::Write);
    f.Write(mb);
    f.Close();
}

// Reads len bytes from mb at its position.
array<uint8> ReadBytes(MemoryBuffer@ mb, int len)
{
    array<uint8> r;
    r.Resize(len);
    for (int i = 0; i < len; ++i)
    {
        r[i] = mb.ReadUInt8();
        if ((i & 0xFFF) == 0xFFF)
            Work(4096);
    }
    return r;
}

void WriteBytes(MemoryBuffer@ mb, const array<uint8> &in b)
{
    for (uint i = 0; i < b.Length; ++i)
    {
        mb.Write(b[i]);
        if ((i & 0xFFF) == 0xFFF)
            Work(4096);
    }
}

string BytesToString(const array<uint8> &in b, int start, int len)
{
    MemoryBuffer mb(len);
    mb.Seek(0);
    for (int i = 0; i < len; ++i)
        mb.Write(b[start + i]);
    mb.Seek(0);
    return mb.ReadString(len);
}

array<uint8> StringToBytes(const string &in s)
{
    array<uint8> r;
    r.Resize(s.Length);
    for (int i = 0; i < s.Length; ++i)
        r[i] = s[i];
    return r;
}

}
