// LZO1X, the compression of Gbx file bodies.
namespace LocalRecords::RespawnStrip
{

enum LzoState
{
    StLoop,
    StFirstLiteral,
    StMatch,
    StMatchDone,
    StMatchNext,
    StEnd
}

class LzoReader
{
    MemoryBuffer@ m_Src;
    uint8 m_Last = 0;      // last byte read
    uint8 m_BeforeLast = 0;

    LzoReader(MemoryBuffer@ src)
    {
        @m_Src = src;
    }

    int Next()
    {
        m_BeforeLast = m_Last;
        m_Last = m_Src.ReadUInt8();
        return m_Last;
    }

    // Length of a run: the base plus 255 per zero byte plus the final byte.
    int RunLength(int base)
    {
        int t = 0;
        int b = Next();
        while (b == 0)
        {
            t += 255;
            b = Next();
        }
        return t + base + b;
    }
}

class LzoResult
{
    array<uint8> m_Data;
    // A point where the stream can be cut: the compressed bytes before
    // m_SplitInput (relative to the stream start) produce m_Data before
    // m_SplitOutput, and the decoder then expects a new instruction (state
    // Loop). It is the last such point before the replay's ghost list.
    int m_SplitInput = 0;
    int m_SplitOutput = 0;
}

// Decompresses the LZO1X stream at the position of src (len bytes) into
// outSize bytes. The body starts with the map chunk (id, size, data); cut
// points are only recorded up to its end.
LzoResult@ LzoDecompress(MemoryBuffer@ src, int len, int outSize)
{
    LzoResult result;
    result.m_Data.Resize(outSize);
    LzoReader r(src);
    const int start = int(src.GetPosition());
    int op = 0;
    int m = 0;
    int t = 0;
    int limit = -1;
    LzoState state;

    // The first byte may start with a literal run; peek at it.
    const int first = src.ReadUInt8();
    src.Seek(start);
    if (first > 17)
    {
        t = r.Next() - 17;
        if (t < 4)
        {
            state = LzoState::StMatchNext;
        }
        else
        {
            for (int i = 0; i < t; ++i)
                result.m_Data[op++] = uint8(r.Next());
            state = LzoState::StFirstLiteral;
        }
    }
    else
    {
        state = LzoState::StLoop;
    }

    while (state != LzoState::StEnd)
    {
        Work(8);
        if (limit < 0 && op >= 8)
            limit = 8 + ReadI32(result.m_Data, 4);

        switch (state)
        {
            case LzoState::StLoop:
            {
                if (op == 0 || op <= limit)
                {
                    result.m_SplitInput = int(src.GetPosition()) - start;
                    result.m_SplitOutput = op;
                }
                t = r.Next();
                if (t >= 16)
                {
                    state = LzoState::StMatch;
                    break;
                }
                if (t == 0)
                    t = r.RunLength(15);
                for (int i = 0; i < t + 3; ++i)
                    result.m_Data[op++] = uint8(r.Next());
                Work(t);
                state = LzoState::StFirstLiteral;
                break;
            }
            case LzoState::StFirstLiteral:
            {
                t = r.Next();
                if (t >= 16)
                {
                    state = LzoState::StMatch;
                    break;
                }
                m = op - (1 + 0x0800) - (t >> 2) - (r.Next() << 2);
                for (int i = 0; i < 3; ++i)
                    result.m_Data[op++] = result.m_Data[m++];
                state = LzoState::StMatchDone;
                break;
            }
            case LzoState::StMatch:
            {
                if (t >= 64)
                {
                    m = op - 1 - ((t >> 2) & 7) - (r.Next() << 3);
                    t = (t >> 5) - 1;
                }
                else if (t >= 32)
                {
                    t &= 31;
                    if (t == 0)
                        t = r.RunLength(31);
                    const int b0 = r.Next();
                    const int b1 = r.Next();
                    m = op - 1 - ((b0 >> 2) + (b1 << 6));
                }
                else if (t >= 16)
                {
                    m = op - ((t & 8) << 11);
                    t &= 7;
                    if (t == 0)
                        t = r.RunLength(7);
                    const int b0 = r.Next();
                    const int b1 = r.Next();
                    m -= (b0 >> 2) + (b1 << 6);
                    if (m == op)
                    {
                        state = LzoState::StEnd;
                        break;
                    }
                    m -= 0x4000;
                }
                else
                {
                    m = op - 1 - (t >> 2) - (r.Next() << 2);
                    for (int i = 0; i < 2; ++i)
                        result.m_Data[op++] = result.m_Data[m++];
                    state = LzoState::StMatchDone;
                    break;
                }
                for (int i = 0; i < t + 2; ++i)
                    result.m_Data[op++] = result.m_Data[m++];
                Work(t);
                state = LzoState::StMatchDone;
                break;
            }
            case LzoState::StMatchDone:
            {
                t = r.m_BeforeLast & 3;
                state = t == 0 ? LzoState::StLoop : LzoState::StMatchNext;
                break;
            }
            case LzoState::StMatchNext:
            {
                for (int i = 0; i < t; ++i)
                    result.m_Data[op++] = uint8(r.Next());
                t = r.Next();
                state = LzoState::StMatch;
                break;
            }
        }
    }

    if (op != outSize)
        throw("LZO output size mismatch: " + op + " != " + outSize);
    if (int(src.GetPosition()) != start + len)
        throw("LZO input not fully consumed");
    return result;
}

// LZO1X instructions for data as one literal run (valid where the decoder
// expects a new instruction), followed by the end of stream marker.
array<uint8> LzoLiteralTail(const array<uint8> &in data)
{
    const int n = int(data.Length);
    if (n < 4)
        throw("LZO literal run too short");
    ByteWriter w;
    if (n - 3 <= 15)
    {
        w.U8(n - 3);
    }
    else
    {
        w.U8(0);
        int r = n - 3 - 15;
        while (r > 255)
        {
            w.U8(0);
            r -= 255;
        }
        w.U8(r);
    }
    w.Bytes(data);
    w.U8(0x11); w.U8(0); w.U8(0);
    return w.m_Data;
}

}
