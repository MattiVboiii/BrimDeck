using System.Text.Json;

namespace BrimDeck.Core;

// Time left and time to full for a wireless device, worked out from how its percent moved while BrimDeck was reading it
// (DeviceBatteryPace). Null where there is not yet enough of a slope, or the reading is too coarse to trust.
public readonly record struct DeviceBatteryEstimate(TimeSpan? TimeLeft, TimeSpan? TimeToFull);

// Remembers recent charge readings per device while the setting is on, and turns a same-mode slope into an estimate. Fed from
// the devices' existing reports only: it never asks a device for anything further. Kept across runs in device-battery-pace.json
// (DeviceBatteryPaceStore) while the setting stays on; cleared when it is turned off.
//
// The slope uses recognized time only: each Observe while the device is in the list adds the short gap since it was last seen
// (MaxAway). Gaps longer than that (BrimDeck closed, devices not watched, or the device gone) do not count. Call Observe on a
// steady tick while estimates are on so stable percentages still accrue recognized time.
public sealed class DeviceBatteryPace
{
    public const int MaxSamples = 48;
    public static readonly TimeSpan KeepFor = TimeSpan.FromDays(7);
    // A discharge that has barely moved is noise on a mouse that reports in whole percents; charging usually moves faster.
    public static readonly TimeSpan MinDischargeSpan = TimeSpan.FromMinutes(5);
    public static readonly TimeSpan MinChargeSpan = TimeSpan.FromMinutes(2);
    // How often the app should call Observe while estimates are on, so recognition keeps accruing between percent changes.
    public static readonly TimeSpan TickEvery = TimeSpan.FromSeconds(30);
    // Longer than this since the device was last seen: BrimDeck was away or the device left the list; do not count that gap.
    public static readonly TimeSpan MaxAway = TimeSpan.FromMinutes(2);
    // Older pace files have no activeHours; wall gaps up to this many hours are treated as recognized when loading them.
    private const double LegacyGapHours = 3;
    // A 1 % bump from a reconnect or a coarse meter is noise; more than that starts a new slope.
    public const int ReverseSlackPercent = 1;

    private sealed class SampleRow
    {
        public DateTimeOffset At { get; set; }
        public int Percent { get; set; }
        public bool Charging { get; set; }
        // Null in files written before recognized-time tracking.
        public double? ActiveHours { get; set; }
    }
    private sealed class DeviceRow
    {
        public string Key { get; set; } = "";
        public List<SampleRow> Samples { get; set; } = [];
    }

    private readonly record struct Sample(DateTimeOffset At, int Percent, bool Charging, double ActiveHours);

    private readonly Dictionary<string, List<Sample>> _series = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTimeOffset> _lastSeen = new(StringComparer.Ordinal);
    private readonly Dictionary<string, double> _activeHours = new(StringComparer.Ordinal);
    private readonly object _gate = new();

    // Set when the kept samples changed; cleared by Serialize.
    public bool Dirty { get; private set; }

    // Drops every kept reading. The file is erased by DeviceBatteryPaceStore when the setting is turned off.
    public void Clear()
    {
        lock (_gate)
        {
            _series.Clear();
            _lastSeen.Clear();
            _activeHours.Clear();
            Dirty = false;
        }
    }

    // Replaces what is kept with a file's contents (Start), trimmed to what is still worth keeping.
    public void Load(string? json, DateTimeOffset now)
    {
        lock (_gate)
        {
            _series.Clear();
            _lastSeen.Clear();
            _activeHours.Clear();
            foreach (var (key, list) in Parse(json, now))
            {
                _series[key] = list;
                _activeHours[key] = list[^1].ActiveHours;
            }
            Dirty = false;
        }
    }

    // Accrues recognized time for devices currently in the list, and records a sample when percent or charging changed.
    // Earlier / asleep / stepped readings are skipped. Call on each roster change and on TickEvery while estimates are on.
    public void Observe(IReadOnlyList<DeviceBattery> devices, DateTimeOffset now)
    {
        lock (_gate)
        {
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var device in devices)
            {
                if (!Eligible(device)) continue;
                string key = device.Key;
                seen.Add(key);
                int percent = Devices.Clamp(device.Lowest!.Value);
                bool charging = device.Charging;
                if (!_series.TryGetValue(key, out var list)) _series[key] = list = [];
                if (Trim(list, now)) Dirty = true;

                double active = _activeHours.TryGetValue(key, out var hours) ? hours : list.Count > 0 ? list[^1].ActiveHours : 0;
                if (_lastSeen.TryGetValue(key, out var lastSeen))
                {
                    var gap = now - lastSeen;
                    if (gap > TimeSpan.Zero && gap <= MaxAway) active += gap.TotalHours;
                }
                _lastSeen[key] = now;
                _activeHours[key] = active;

                if (list.Count > 0)
                {
                    var last = list[^1];
                    if (last.Percent == percent && last.Charging == charging) continue;
                }
                list.Add(new Sample(now, percent, charging, active));
                if (list.Count > MaxSamples) list.RemoveRange(0, list.Count - MaxSamples);
                Dirty = true;
            }
            foreach (var key in _lastSeen.Keys.Where(key => !seen.Contains(key)).ToList()) _lastSeen.Remove(key);
            foreach (var key in _series.Keys.Where(key => !seen.Contains(key)).ToList())
            {
                if (Trim(_series[key], now)) Dirty = true;
                if (_series[key].Count == 0)
                {
                    _series.Remove(key);
                    _activeHours.Remove(key);
                    Dirty = true;
                }
            }
        }
    }

    public DeviceBatteryEstimate Of(DeviceBattery device, DateTimeOffset now)
    {
        if (!Eligible(device)) return default;
        lock (_gate)
        {
            if (!_series.TryGetValue(device.Key, out var list)) return default;
            Trim(list, now);
            bool charging = device.Charging;
            var mode = new List<Sample>();
            for (int i = list.Count - 1; i >= 0; i--)
            {
                if (list[i].Charging != charging) break;
                mode.Add(list[i]);
            }
            if (mode.Count < 2) return default;
            mode.Reverse();
            int percent = Devices.Clamp(device.Lowest!.Value);
            return FromPoints(Session(mode, charging), charging, percent) ?? default;
        }
    }

    // The detail line's estimate, or that readings are still being collected while the setting is on; null when this device
    // cannot be estimated (no level, asleep, earlier, or stepped).
    public string? Status(DeviceBattery device, DateTimeOffset now)
    {
        if (!Eligible(device)) return null;
        var estimate = Of(device, now);
        if (estimate.TimeToFull is { } full)
            return Loc.T("约 " + PowerFormat.Duration(full) + " 充满", "~" + PowerFormat.Duration(full) + " to full");
        if (estimate.TimeLeft is { } left)
            return Loc.T("约 " + PowerFormat.Duration(left) + " 可用", "~" + PowerFormat.Duration(left) + " left");
        return Loc.T("正在收集电量数据…", "Collecting battery data…");
    }

    public string Serialize()
    {
        lock (_gate)
        {
            // Stamp accrued recognition onto the latest sample so a restart does not lose time since the last percent change.
            foreach (var (key, list) in _series)
            {
                if (list.Count == 0 || !_activeHours.TryGetValue(key, out var active)) continue;
                var last = list[^1];
                if (active > last.ActiveHours) list[^1] = last with { ActiveHours = active };
            }
            Dirty = false;
            var rows = _series.OrderBy(pair => pair.Key, StringComparer.Ordinal)
                .Select(pair => new DeviceRow
                {
                    Key = pair.Key,
                    Samples = [.. pair.Value.Select(sample => new SampleRow
                    {
                        At = sample.At,
                        Percent = sample.Percent,
                        Charging = sample.Charging,
                        ActiveHours = sample.ActiveHours
                    })]
                }).ToList();
            return JsonSerializer.Serialize(rows, Options);
        }
    }

    public static DeviceBatteryPace FromFile(string? json, DateTimeOffset now)
    {
        var pace = new DeviceBatteryPace();
        pace.Load(json, now);
        return pace;
    }

    private static Dictionary<string, List<Sample>> Parse(string? json, DateTimeOffset now)
    {
        var series = new Dictionary<string, List<Sample>>(StringComparer.Ordinal);
        if (string.IsNullOrWhiteSpace(json)) return series;
        try
        {
            var rows = JsonSerializer.Deserialize<List<DeviceRow>>(json, Options) ?? [];
            foreach (var row in rows.Where(row => row is { Key.Length: > 0 }).Take(256))
            {
                var list = new List<Sample>();
                bool legacy = false;
                foreach (var sample in (row.Samples ?? []).Where(sample => sample.Percent is >= 0 and <= 100).Take(MaxSamples))
                {
                    legacy |= sample.ActiveHours is null;
                    list.Add(new Sample(sample.At, sample.Percent, sample.Charging, sample.ActiveHours ?? 0));
                }
                list.Sort((a, b) => a.At.CompareTo(b.At));
                if (legacy && list.Count > 0)
                {
                    double active = 0;
                    list[0] = list[0] with { ActiveHours = 0 };
                    for (int i = 1; i < list.Count; i++)
                    {
                        var gap = list[i].At - list[i - 1].At;
                        if (gap > TimeSpan.Zero) active += Math.Min(gap.TotalHours, LegacyGapHours);
                        list[i] = list[i] with { ActiveHours = active };
                    }
                }
                Trim(list, now);
                if (list.Count > MaxSamples) list.RemoveRange(0, list.Count - MaxSamples);
                if (list.Count > 0) series[row.Key] = list;
            }
        }
        catch (JsonException) { }
        return series;
    }

    // The newest suffix that still moves with the mode. A reverse bump, or a percent step with no recognized time
    // between the samples (device was away), starts a new slope.
    private static List<Sample> Session(List<Sample> mode, bool charging)
    {
        int start = mode.Count - 1;
        for (int i = mode.Count - 2; i >= 0; i--)
        {
            if (mode[i + 1].ActiveHours <= mode[i].ActiveHours) break;
            int delta = mode[i + 1].Percent - mode[i].Percent;
            if (charging ? delta < -ReverseSlackPercent : delta > ReverseSlackPercent) break;
            start = i;
        }
        return mode.GetRange(start, mode.Count - start);
    }

    private static DeviceBatteryEstimate? FromPoints(List<Sample> points, bool charging, int percent)
    {
        if (points.Count < 2) return null;
        var last = points[^1];
        int first = -1;
        for (int i = 0; i < points.Count; i++)
        {
            if (points[i].Percent != last.Percent) { first = i; break; }
        }
        if (first < 0) return null;
        double hours = last.ActiveHours - points[first].ActiveHours;
        var min = charging ? MinChargeSpan : MinDischargeSpan;
        if (hours * 3600 < min.TotalSeconds || hours <= 0) return null;
        double rate = (last.Percent - points[first].Percent) / hours;
        if (charging)
        {
            if (rate < 0.5 || percent >= 100) return null;
            return new(null, TimeSpan.FromHours((100 - percent) / rate));
        }
        if (rate > -0.05 || percent <= 0) return null;
        return new(TimeSpan.FromHours(percent / -rate), null);
    }

    private static bool Eligible(DeviceBattery device)
        => device.Lowest is not null && !device.Earlier && !device.Asleep && device.Accuracy != BatteryAccuracy.Steps;

    private static bool Trim(List<Sample> list, DateTimeOffset now)
    {
        var keep = now - KeepFor;
        int drop = 0;
        while (drop < list.Count && list[drop].At < keep) drop++;
        if (drop == 0) return false;
        list.RemoveRange(0, drop);
        return true;
    }

    private static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };
}
