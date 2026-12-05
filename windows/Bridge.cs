using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Linq;
using NAudio.CoreAudioApi;
using NAudio.Wave;

public sealed class XvfWindowsMic : IWaveProvider
{
    const int Samples = 320;
    const int FrameBytes = 2 * Samples;
    const int PrebufferFrames = 3;
    // Keep up to half a second of contiguous speech across a scheduling stall.
    const int MaxQueuedFrames = 25;
    // Documentation examples (RFC 5737 TEST-NET-1 and IANA documentation MAC). Replace for a real deployment.
    static readonly IPAddress Board = IPAddress.Parse("192.0.2.40");
    readonly Dictionary<ulong, byte[]> pending = new Dictionary<ulong, byte[]>();
    byte[] current = new byte[FrameBytes];
    int offset = FrameBytes;
    int silenceBytes;
    int consecutiveQuiet;
    bool playing, initialized;
    uint boot;
    ulong next, newest;
    long accepted, audible, concealed, reads;
    public WaveFormat WaveFormat { get; } = new WaveFormat(16000, 16, 1);

    static ulong BigEndian(byte[] b, int pos, int len)
    {
        ulong value = 0;
        for (int i = 0; i < len; i++) value = (value << 8) | b[pos + i];
        return value;
    }

    static bool IsQuiet(byte[] pcm)
    {
        for (int i = 0; i < pcm.Length; i += 2)
            if (Math.Abs((int)BitConverter.ToInt16(pcm, i)) >= 32) return false;
        return true;
    }

    public bool Accept(byte[] b, int length, IPAddress peer)
    {
        if (!Board.Equals(peer) || length != 680 || BigEndian(b, 0, 4) != 0x58564631 ||
            b[4] != 1 || b[5] != 40 || BigEndian(b, 8, 8) != 0x00005e005301UL ||
            BigEndian(b, 32, 2) != 16000 || BigEndian(b, 34, 2) != Samples ||
            BigEndian(b, 36, 2) != FrameBytes || b[38] != 1 || b[39] != 1) return false;
        uint packetBoot = (uint)BigEndian(b, 16, 4);
        ulong sample = BigEndian(b, 24, 8);
        if (packetBoot == 0 || sample % Samples != 0) return false;
        lock (pending)
        {
            if (!initialized || boot != packetBoot || (sample > newest && sample - newest > 12 * Samples))
            {
                pending.Clear();
                next = newest = sample;
                boot = packetBoot;
                initialized = true;
                playing = false;
                offset = FrameBytes;
                silenceBytes = 0;
                consecutiveQuiet = 0;
            }
            if (sample < next || pending.ContainsKey(sample)) return false;
            if (sample - next >= MaxQueuedFrames * Samples)
            {
                next = sample - (MaxQueuedFrames - 1) * Samples;
                foreach (var stale in pending.Keys.Where(k => k < next).ToArray()) pending.Remove(stale);
            }
            var pcm = new byte[FrameBytes];
            Buffer.BlockCopy(b, 40, pcm, 0, FrameBytes);
            pending.Add(sample, pcm);
            if (!IsQuiet(pcm)) audible++;
            newest = Math.Max(newest, sample);
            accepted++;
            return true;
        }
    }

    public int Read(byte[] output, int start, int count)
    {
        lock (pending)
        {
            reads++;
            int written = 0;
            while (written < count)
            {
                if (offset == FrameBytes)
                {
                    if (!playing && pending.Count >= PrebufferFrames)
                    {
                        // Device time already advanced during the underrun. Only skip missing
                        // frames covered by that silence, never audio already in the queue.
                        var first = pending.Keys.Min();
                        next += Math.Min(first - next, (ulong)(silenceBytes / FrameBytes) * Samples);
                        silenceBytes = 0;
                        playing = true;
                    }
                    if (!playing || (pending.Count == 0 && next > newest))
                    {
                        playing = false;
                        consecutiveQuiet = 0;
                        Array.Clear(output, start + written, count - written);
                        silenceBytes = (int)Math.Min(MaxQueuedFrames * FrameBytes,
                                                     (long)silenceBytes + count - written);
                        break;
                    }
                    if (pending.TryGetValue(next, out var frame))
                    {
                        current = frame;
                        pending.Remove(next);
                        consecutiveQuiet = IsQuiet(frame) ? Math.Min(5, consecutiveQuiet + 1) : 0;
                        // Pay back burst latency only inside a sustained near-silent pause.
                        // Keep at least five frames of headroom and protect the next onset.
                        int quietFramesNeeded = newest - next >= 9 * Samples ? 2 : 5;
                        if (consecutiveQuiet >= quietFramesNeeded && newest - next >= 6 * Samples &&
                            pending.TryGetValue(next + Samples, out var quiet) && IsQuiet(quiet) &&
                            pending.TryGetValue(next + 2 * Samples, out var guard) && IsQuiet(guard))
                        {
                            pending.Remove(next + Samples);
                            next += Samples;
                            consecutiveQuiet = 0;
                        }
                    }
                    else
                    {
                        current = new byte[FrameBytes];
                        consecutiveQuiet = 0;
                        concealed++;
                    }
                    next += Samples;
                    offset = 0;
                }
                int n = Math.Min(count - written, FrameBytes - offset);
                Buffer.BlockCopy(current, offset, output, start + written, n);
                written += n;
                offset += n;
            }
        }
        return count;
    }

    static Socket OpenReceiver()
    {
        var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        try
        {
            socket.ExclusiveAddressUse = true;
            socket.ReceiveBufferSize = 256 * 1024;
            socket.ReceiveTimeout = 500;
            socket.Bind(new IPEndPoint(IPAddress.Parse("192.0.2.30"), 12345));
            return socket;
        }
        catch { socket.Dispose(); throw; }
    }

    void Publish(string path)
    {
        string status;
        lock (pending)
        {
            status = $"{Environment.ProcessId} {accepted} {audible} {reads} {concealed}";
        }
        try
        {
            File.WriteAllText(path + ".tmp", status);
            File.Move(path + ".tmp", path, true);
        }
        // Heartbeat readers or a file scanner can briefly lock either file.
        // The supervisor checks freshness independently if publication stays broken.
        catch (IOException ex) when ((ex.HResult & 0xffff) == 32 || (ex.HResult & 0xffff) == 33) { }
        catch (UnauthorizedAccessException) { }
    }

    public static void Run(bool probe)
    {
        using var devices = new MMDeviceEnumerator();
        using var cable = devices.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active)
            .SingleOrDefault(d => d.FriendlyName == "CABLE Input (VB-Audio Virtual Cable)");
        if (!probe && cable == null) throw new InvalidOperationException("VB-CABLE playback endpoint is unavailable.");
        var source = new XvfWindowsMic();
        using var socket = OpenReceiver();
        using var sink = probe ? null : new WasapiOut(cable, AudioClientShareMode.Shared, true, 40);
        if (sink != null) { sink.Init(source); sink.Play(); }
        var packet = new byte[2048];
        var expected = new byte[FrameBytes];
        var output = new byte[FrameBytes];
        EndPoint peer = new IPEndPoint(IPAddress.Any, 0);
        var timer = Stopwatch.StartNew();
        string healthPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                         "XVFNetworkMic", "bridge.health");
        // Optional one-shot diagnostic. Store timing and frame IDs only, off the receive loop.
        string traceRequest = Path.ChangeExtension(healthPath, "trace-request");
        bool tracing = !probe && File.Exists(traceRequest);
        var arrivals = tracing ? new List<(uint Boot, uint Seq, long Qpc)>(4096) : null;
        if (tracing) File.Delete(traceRequest);
        long nextReport = 0;
        int checkedFrames = 0;
        while (!probe || timer.Elapsed.TotalSeconds < 5)
        {
            if (!probe && timer.ElapsedMilliseconds >= nextReport)
            {
                source.Publish(healthPath);
                nextReport = timer.ElapsedMilliseconds + 1000;
                if (arrivals != null && timer.ElapsedMilliseconds >= 75000)
                {
                    var snapshot = arrivals;
                    arrivals = null;
                    System.Threading.Tasks.Task.Run(() =>
                    {
                        string path = Path.ChangeExtension(healthPath, "arrivals.csv");
                        try
                        {
                            using (var writer = new StreamWriter(path + ".tmp"))
                            {
                                writer.WriteLine("boot,seq,qpc,frequency");
                                foreach (var row in snapshot)
                                    writer.WriteLine($"{row.Boot},{row.Seq},{row.Qpc},{Stopwatch.Frequency}");
                            }
                            File.Move(path + ".tmp", path, true);
                        }
                        catch (IOException) { }
                        catch (UnauthorizedAccessException) { }
                    });
                }
            }
            if (sink != null && sink.PlaybackState != PlaybackState.Playing)
                throw new InvalidOperationException("Virtual playback endpoint stopped.");
            int n;
            try { n = socket.ReceiveFrom(packet, ref peer); }
            catch (SocketException ex) when (ex.SocketErrorCode == SocketError.TimedOut) { continue; }
            long receivedAt = arrivals == null ? 0 : Stopwatch.GetTimestamp();
            var address = ((IPEndPoint)peer).Address;
            if (arrivals != null && n == 680 && Board.Equals(address) && BigEndian(packet, 0, 4) == 0x58564631)
                arrivals.Add(((uint)BigEndian(packet, 16, 4), (uint)BigEndian(packet, 20, 4), receivedAt));
            if (!source.Accept(packet, n, address)) continue;
            if (probe)
            {
                // Compare each available original frame to the PCM produced by the actual playout provider.
                lock (source.pending)
                {
                    if (!source.playing && source.pending.Count < PrebufferFrames) continue;
                    if (!source.pending.TryGetValue(source.next, out var original)) { source.Read(output, 0, FrameBytes); continue; }
                    Buffer.BlockCopy(original, 0, expected, 0, FrameBytes);
                    source.Read(output, 0, FrameBytes);
                    if (!output.AsSpan().SequenceEqual(expected)) throw new InvalidOperationException("PCM mismatch");
                    checkedFrames++;
                }
            }
        }
        if (probe && checkedFrames < 10) throw new InvalidOperationException("Insufficient direct XVF1 frames.");
        Console.WriteLine($"Board={Board} valid={source.accepted} checkedPCM={checkedFrames} concealed={source.concealed} cable={cable?.FriendlyName}");
    }
}
