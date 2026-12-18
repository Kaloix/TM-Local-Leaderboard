// The ghost's recorded entity data (CPlugEntRecordData, chunk 0x0911F000,
// version 11, after zlib decompression).
namespace LocalRecords::RespawnStrip
{

class Reader
{
    const array<uint8>@ m_B;
    int m_P = 0;

    Reader(const array<uint8> &in b)
    {
        @m_B = b;
    }

    uint8 U8() { return m_B[m_P++]; }
    uint U32() { uint v = ReadU32(m_B, m_P); m_P += 4; return v; }
    int I32() { return int(U32()); }

    array<uint8> Bytes(int n)
    {
        array<uint8> r = Slice(m_B, m_P, n);
        m_P += n;
        return r;
    }

    array<uint8> Data()
    {
        return Bytes(I32());
    }
}

class Notice
{
    int m_Type;
    int m_Time;
    array<uint8> m_Data;
}

class Ent
{
    int m_DescIndex;
    uint m_ClassId;
    int m_SceneUId;
    int m_Begin;
    int m_End;
    int m_U04;
    int m_SampleSize = 0;
    array<int> m_Times;
    array<array<uint8>@> m_Samples;
    array<Notice@> m_Notices;

    void RemoveSample(uint i)
    {
        m_Times.RemoveAt(i);
        m_Samples.RemoveAt(i);
    }
}

class EntRecord
{
    int m_Start;
    int m_End;
    array<uint8> m_DescsRaw;  // entity and notice descriptions, kept verbatim
    array<uint> m_DescClassIds;
    array<Ent@> m_Ents;
    array<Notice@> m_Bulk;
    array<uint8> m_Rest;

    EntRecord(const array<uint8> &in b)
    {
        Reader r(b);
        m_Start = r.I32();
        m_End = r.I32();

        const int descStart = r.m_P;
        const uint numDescs = r.U32();
        for (uint i = 0; i < numDescs; ++i)
        {
            m_DescClassIds.InsertLast(r.U32());
            r.I32(); r.I32(); r.I32();
            r.Data();
            r.I32();
        }
        const uint numNoticeDescs = r.U32();
        r.m_P += int(numNoticeDescs) * 12;
        m_DescsRaw = Slice(b, descStart, r.m_P - descStart);

        bool hasNext = r.U8() != 0;
        while (hasNext)
        {
            Ent@ e = Ent();
            e.m_DescIndex = r.I32();
            e.m_ClassId = m_DescClassIds[e.m_DescIndex];
            e.m_SceneUId = r.I32();
            e.m_Begin = r.I32();
            e.m_End = r.I32();
            e.m_U04 = r.I32();

            // Samples are stored column by column, each byte delta-encoded
            // against the same byte of the previous sample.
            const int n = r.I32();
            if (n > 0)
            {
                e.m_SampleSize = r.I32();
                int t = 0;
                for (int k = 0; k < n; ++k)
                {
                    t += r.I32();
                    e.m_Times.InsertLast(t);
                    e.m_Samples.InsertLast(array<uint8>(e.m_SampleSize, 0));
                }
                for (int i = 0; i < e.m_SampleSize; ++i)
                {
                    uint8 acc = 0;
                    for (int k = 0; k < n; ++k)
                    {
                        acc += r.U8();
                        e.m_Samples[k][i] = acc;
                    }
                    Work(n);
                }
            }

            hasNext = r.U8() != 0;
            while (r.U8() != 0)
            {
                Notice@ no = Notice();
                no.m_Type = r.I32();
                no.m_Time = r.I32();
                no.m_Data = r.Data();
                e.m_Notices.InsertLast(no);
            }
            m_Ents.InsertLast(e);
        }

        while (r.U8() != 0)
        {
            Notice@ no = Notice();
            no.m_Type = r.I32();
            no.m_Time = r.I32();
            no.m_Data = r.Data();
            m_Bulk.InsertLast(no);
        }

        m_Rest = Slice(b, r.m_P, int(b.Length) - r.m_P);
    }

    array<uint8> Serialize()
    {
        ByteWriter w;
        w.I32(m_Start);
        w.I32(m_End);
        w.Bytes(m_DescsRaw);

        w.U8(m_Ents.Length > 0 ? 1 : 0);
        for (uint i = 0; i < m_Ents.Length; ++i)
        {
            Ent@ e = m_Ents[i];
            w.I32(e.m_DescIndex);
            w.I32(e.m_SceneUId);
            w.I32(e.m_Begin);
            w.I32(e.m_End);
            w.I32(e.m_U04);

            const uint n = e.m_Samples.Length;
            w.I32(int(n));
            if (n > 0)
            {
                w.I32(e.m_SampleSize);
                int prev = 0;
                for (uint k = 0; k < n; ++k)
                {
                    w.I32(e.m_Times[k] - prev);
                    prev = e.m_Times[k];
                }
                for (int j = 0; j < e.m_SampleSize; ++j)
                {
                    uint8 acc = 0;
                    for (uint k = 0; k < n; ++k)
                    {
                        const uint8 v = e.m_Samples[k][j];
                        w.U8(uint8(v - acc));
                        acc = v;
                    }
                    Work(int(n));
                }
            }

            w.U8(i + 1 < m_Ents.Length ? 1 : 0);
            WriteNotices(w, e.m_Notices);
        }

        WriteNotices(w, m_Bulk);
        w.Bytes(m_Rest);
        return w.m_Data;
    }

    void WriteNotices(ByteWriter@ w, const array<Notice@> &in notices)
    {
        for (uint i = 0; i < notices.Length; ++i)
        {
            w.U8(1);
            w.I32(notices[i].m_Type);
            w.I32(notices[i].m_Time);
            w.Data(notices[i].m_Data);
        }
        w.U8(0);
    }
}

}
