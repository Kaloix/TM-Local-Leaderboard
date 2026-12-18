// zlib (deflate), the compression of the ghost's recorded samples.
// The decoder follows the structure of zlib's reference decoder puff.c.
namespace LocalRecords::RespawnStrip
{

const array<int> LEN_BASE = {3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
const array<int> LEN_EXTRA = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
const array<int> DIST_BASE = {1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
const array<int> DIST_EXTRA = {0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13};
const array<int> CODE_LEN_ORDER = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};

class Huffman
{
    array<int> m_Count;   // number of codes of each length
    array<int> m_Symbol;  // symbols ordered by code

    Huffman() {}

    Huffman(const array<int> &in lengths, int start, int n)
    {
        m_Count = array<int>(16, 0);
        m_Symbol = array<int>(n, 0);
        for (int i = 0; i < n; ++i)
            m_Count[lengths[start + i]]++;
        array<int> offs(16, 0);
        for (int l = 1; l < 15; ++l)
            offs[l + 1] = offs[l] + m_Count[l];
        for (int i = 0; i < n; ++i)
        {
            const int l = lengths[start + i];
            if (l != 0)
                m_Symbol[offs[l]++] = i;
        }
    }
}

class Inflater
{
    const array<uint8>@ m_Src;
    int m_Ip;
    uint m_BitBuf = 0;
    int m_BitCnt = 0;
    array<uint8> m_Out;
    int m_Op = 0;

    Inflater(const array<uint8> &in src, int start, int outSize)
    {
        @m_Src = src;
        m_Ip = start;
        m_Out.Resize(outSize);
    }

    int Bits(int n)
    {
        uint v = m_BitBuf;
        while (m_BitCnt < n)
        {
            v |= uint(m_Src[m_Ip++]) << m_BitCnt;
            m_BitCnt += 8;
        }
        m_BitBuf = n == 32 ? 0 : v >> n;
        m_BitCnt -= n;
        return int(v & uint((1 << n) - 1));
    }

    int Decode(Huffman@ h)
    {
        int code = 0;
        int first = 0;
        int index = 0;
        for (int l = 1; l < 16; ++l)
        {
            code |= Bits(1);
            const int count = h.m_Count[l];
            if (code - count < first)
                return h.m_Symbol[index + (code - first)];
            index += count;
            first += count;
            first <<= 1;
            code <<= 1;
        }
        throw("invalid Huffman code");
        return -1;
    }

    void Codes(Huffman@ lenCode, Huffman@ distCode)
    {
        while (true)
        {
            Work(1);
            int sym = Decode(lenCode);
            if (sym < 256)
            {
                m_Out[m_Op++] = uint8(sym);
            }
            else if (sym == 256)
            {
                return;
            }
            else
            {
                sym -= 257;
                const int len = LEN_BASE[sym] + Bits(LEN_EXTRA[sym]);
                const int d = Decode(distCode);
                const int dist = DIST_BASE[d] + Bits(DIST_EXTRA[d]);
                for (int i = 0; i < len; ++i)
                {
                    m_Out[m_Op] = m_Out[m_Op - dist];
                    m_Op++;
                }
            }
        }
    }

    array<uint8> Run()
    {
        m_Ip += 2; // zlib header
        int last = 0;
        do
        {
            last = Bits(1);
            const int type = Bits(2);
            if (type == 0)
            {
                m_BitBuf = 0;
                m_BitCnt = 0;
                const int len = int(m_Src[m_Ip]) | (int(m_Src[m_Ip + 1]) << 8);
                m_Ip += 4;
                for (int i = 0; i < len; ++i)
                    m_Out[m_Op++] = m_Src[m_Ip++];
            }
            else if (type == 1)
            {
                array<int> lengths(288);
                for (int i = 0; i < 288; ++i)
                    lengths[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
                array<int> distLengths(30, 5);
                Codes(Huffman(lengths, 0, 288), Huffman(distLengths, 0, 30));
            }
            else if (type == 2)
            {
                const int nlen = Bits(5) + 257;
                const int ndist = Bits(5) + 1;
                const int ncode = Bits(4) + 4;
                array<int> lengths(320, 0);
                for (int i = 0; i < ncode; ++i)
                    lengths[CODE_LEN_ORDER[i]] = Bits(3);
                Huffman@ lenLenCode = Huffman(lengths, 0, 19);
                int i = 0;
                while (i < nlen + ndist)
                {
                    const int sym = Decode(lenLenCode);
                    if (sym < 16)
                    {
                        lengths[i++] = sym;
                        continue;
                    }
                    int value = 0;
                    int repeat = 0;
                    if (sym == 16)
                    {
                        if (i == 0)
                            throw("invalid length repeat");
                        value = lengths[i - 1];
                        repeat = 3 + Bits(2);
                    }
                    else if (sym == 17)
                    {
                        repeat = 3 + Bits(3);
                    }
                    else
                    {
                        repeat = 11 + Bits(7);
                    }
                    if (i + repeat > nlen + ndist)
                        throw("too many code lengths");
                    for (int r = 0; r < repeat; ++r)
                        lengths[i++] = value;
                }
                Codes(Huffman(lengths, 0, nlen), Huffman(lengths, nlen, ndist));
            }
            else
            {
                throw("invalid deflate block type");
            }
        }
        while (last == 0);

        if (m_Op != int(m_Out.Length))
            throw("inflate output size mismatch");
        return m_Out;
    }
}

array<uint8> ZlibDecompress(const array<uint8> &in src, int start, int outSize)
{
    Inflater inflater(src, start, outSize);
    return inflater.Run();
}

// Wraps data in a zlib stream of uncompressed (stored) deflate blocks.
array<uint8> ZlibStore(const array<uint8> &in data)
{
    ByteWriter w;
    w.U8(0x78); w.U8(0x01);
    const int n = int(data.Length);
    int p = 0;
    while (true)
    {
        const int len = Math::Min(65535, n - p);
        const bool isFinal = p + len >= n;
        w.U8(isFinal ? 1 : 0);
        w.U8(len & 0xFF); w.U8(len >> 8);
        w.U8(~len & 0xFF); w.U8((~len >> 8) & 0xFF);
        w.Bytes(data, p, len);
        p += len;
        if (isFinal)
            break;
    }

    uint a = 1;
    uint b = 0;
    for (int i = 0; i < n; ++i)
    {
        a = (a + data[i]) % 65521;
        b = (b + a) % 65521;
        if ((i & 0xFFF) == 0xFFF)
            Work(4096);
    }
    const uint adler = (b << 16) | a;
    w.U8(adler >> 24); w.U8(adler >> 16); w.U8(adler >> 8); w.U8(adler);
    return w.m_Data;
}

}
