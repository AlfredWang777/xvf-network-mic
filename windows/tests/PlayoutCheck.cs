using System;
using System.Net;

public static class PlayoutCheck
{
    static void Push(XvfWindowsMic bridge, int index, bool quiet = false)
    {
        var packet = new byte[680];
        byte[] header = { 0x58, 0x56, 0x46, 0x31, 1, 40, 0, 0, 0, 0, 0x68, 0xee, 0x8f, 0x50, 0x83, 0x78 };
        header.CopyTo(packet, 0);
        packet[19] = 1;
        int sample = index * 320;
        for (int k = 0; k < 4; k++) packet[31 - k] = (byte)(sample >> (8 * k));
        packet[32] = 0x3e; packet[33] = 0x80;
        packet[34] = 1; packet[35] = 0x40;
        packet[36] = 2; packet[37] = 0x80; packet[38] = packet[39] = 1;
        if (!quiet) Array.Fill(packet, (byte)(index + 1), 40, 640);
        if (!bridge.Accept(packet, packet.Length, IPAddress.Parse("192.0.2.40"))) throw new Exception("rejected frame " + index);
    }

    static void Expect(XvfWindowsMic bridge, int value, int bytes = 640)
    {
        var output = new byte[bytes];
        if (bridge.Read(output, 0, bytes) != bytes || Array.Exists(output, b => b != value))
            throw new Exception("expected complete PCM block with value " + value);
    }

    public static void Run()
    {
        var gap = new XvfWindowsMic();
        for (int i = 0; i < 3; i++) Push(gap, i);
        for (int i = 1; i <= 3; i++) Expect(gap, i);
        Expect(gap, 0, 320); Expect(gap, 0, 320); // one silent frame already delivered
        Push(gap, 5); Push(gap, 4); Push(gap, 6, true);
        Expect(gap, 5); Expect(gap, 6); Expect(gap, 0);

        var burst = new XvfWindowsMic();
        for (int i = 0; i < 20; i++) Push(burst, i);
        for (int i = 1; i <= 20; i++) Expect(burst, i);

        var hole = new XvfWindowsMic();
        Push(hole, 0); Push(hole, 2); Push(hole, 3);
        Expect(hole, 1); Expect(hole, 0); Expect(hole, 3); Expect(hole, 4);

        var limit = new XvfWindowsMic();
        for (int i = 0; i < 31; i++) Push(limit, i);
        for (int i = 7; i <= 31; i++) Expect(limit, i);

        var pause = new XvfWindowsMic();
        for (int i = 0; i < 20; i++) Push(pause, i, i < 12);
        // Shed three quiet frames from this backlog. Keep the final frame before speech.
        for (int i = 0; i < 9; i++) Expect(pause, 0);
        for (int i = 13; i <= 20; i++) Expect(pause, i);
        Console.WriteLine("PASS: silent time counted once, reordered frames, true silence, burst, isolated loss and bounded backlog");
    }
}
