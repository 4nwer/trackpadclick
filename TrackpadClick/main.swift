// TrackpadClick — plays a short click through the speakers on every mouse/trackpad click.
// For Macs whose trackpad haptic (Taptic) feedback has stopped working.
// Runs on macOS 11 Big Sur and newer, Intel and Apple Silicon.
//
// Lightweight by design:
//  - no timers or polling: it only wakes when the system reports a click
//  - the two click sounds are generated once at startup (a few KB in memory)
//  - the audio engine switches itself off after 20 s without clicks,
//    so it uses no CPU or battery while you are reading or typing
//
// Click loudness is set only in the app's own menu. On every click the app reads the
// Mac's current output volume and cancels it out, so turning the Mac's volume up or down
// does not make the click louder or quieter. Limits: the click cannot go above full scale,
// so if the Mac's volume is turned very low the click gets quieter, and when the Mac is
// muted there is no sound at all.
//
// v1.12: new app identifier (com.trackpadclick.app). Login entries from earlier versions that
// start this app are replaced automatically; settings start fresh at their defaults.
//
// v1.11: the synthesised "Mac trackpad (haptic)" sound is removed. "MacBook Pro (recorded)" is
// the default; anyone who had the haptic sound selected is moved to it.
//
// v1.10: third sound, "MacBook Pro (recorded)": a real MacBook Pro trackpad click, kept as
// numbers in the code (see Recorded below). No audio file is bundled or played.
//
// v1.8: lighter on the CPU. The Mac's volume is read again only when it changes (not on every
// click), sounds are generated at the output device's own sample rate so macOS never converts
// them, and pointer movement is watched only while the audio is asleep, until the first move.
//
// v1.6: fixes the first click after typing being cut short. The audio now wakes up as soon
// as the pointer moves or you scroll (before the click), starts with a short silent lead-in so
// the speaker is fully on, and sounds queue instead of cutting each other off.
//
// v1.5: reads the volume the way the volume keys set it (see SystemVolume), quieter level steps
// for more cancel-out room, and a menu line showing down to which Mac volume the click stays steady.
//
// v1.4: the "Mac trackpad (haptic)" sound used to need much more boost than "Classic tick"
// to sound as loud, so it hit the full-scale limit early and the Mac's volume keys took
// over. It is now generated denser and with less deep bass (which small laptop speakers
// barely play), and each style carries its own loudness-matching gain, so the haptic
// sound needs less boost than the tick and stays as independent of the Mac volume.
import AppKit
import AVFoundation
import CoreAudio

// Reads the Mac's output volume so the click can cancel it out.
//
// v1.5: reads the volume the way the volume keys set it. The keys move the system's
// "virtual main volume", which macOS spreads over the speaker's channels; on many Macs the
// speaker's own element-0 control (what v1.4 read) never changes, so nothing was cancelled.
// Now: (1) the virtual main volume, converted to dB with the device's own volume curve;
// (2) otherwise the loudest channel's dB reading across elements 0, 1 and 2.
enum SystemVolume {
    private static let output = kAudioDevicePropertyScopeOutput
    /// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), spelled out so it builds with every SDK.
    private static let virtualMainVolume = AudioObjectPropertySelector(0x766D_7663)

    static func defaultOutputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    /// Reads (or, for the conversion properties, converts in place) one Float32 property.
    private static func float(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ el: UInt32, _ v: inout Float32) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: output, mElement: el)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr
    }

    private static func range(_ dev: AudioDeviceID, _ el: UInt32) -> AudioValueRange? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeRangeDecibels, mScope: output, mElement: el)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var r = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &r) == noErr ? r : nil
    }

    /// The first element that has a dB range, with that range (used to convert dB <-> volume bars).
    private static func curveElement(_ dev: AudioDeviceID) -> (UInt32, AudioValueRange)? {
        for el: UInt32 in [0, 1, 2] { if let r = range(dev, el) { return (el, r) } }
        return nil
    }

    static func isMuted() -> Bool {
        guard let dev = defaultOutputDevice() else { return false }
        for el: UInt32 in [0, 1] {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: output, mElement: el)
            guard AudioObjectHasProperty(dev, &addr) else { continue }
            var m = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &m) == noErr { return m != 0 }
        }
        return false
    }

    /// How far the Mac's volume setting is below maximum, in dB (0 = full volume). nil = unknown.
    static func dbBelowMax() -> (db: Float, source: String)? {
        guard let dev = defaultOutputDevice() else { return nil }
        // 1. The volume the keys and the menu bar slider set, through the device's own curve.
        var scalar = Float32(0)
        if float(dev, virtualMainVolume, 0, &scalar) {
            if let (el, r) = curveElement(dev) {
                var db = scalar
                if float(dev, kAudioDevicePropertyVolumeScalarToDecibels, el, &db) {
                    return (max(0, Float(r.mMaximum) - db), "main volume \(Int((scalar * 100).rounded()))%")
                }
            }
        }
        // 2. The loudest channel's own dB reading.
        var best: Float? = nil
        for el: UInt32 in [0, 1, 2] {
            var db = Float32(0)
            guard float(dev, kAudioDevicePropertyVolumeDecibels, el, &db), let r = range(dev, el) else { continue }
            best = min(best ?? .greatestFiniteMagnitude, max(0, Float(r.mMaximum) - db))
        }
        if let b = best { return (b, "channel dB") }
        return nil   // no readable volume control (e.g. some HDMI outputs): nothing to cancel out
    }

    /// How many times the Mac's volume setting is turning our sound down (1 = Mac volume at maximum).
    /// v1.8: cached. macOS tells us when the volume, mute or output device changes, and only then
    /// is it read again (about ten system calls), instead of on every click. As a safety net for
    /// devices that do not report changes, the cache is also refreshed if older than 2 seconds.
    static func attenuation() -> Float {
        startListening()
        if let c = cached, Date().timeIntervalSince(cachedAt) < 2 { return c }
        let v = dbBelowMax().map { powf(10, $0.db / 20) } ?? 1
        cached = v
        cachedAt = Date()
        return v
    }

    private static var cached: Float?
    private static var cachedAt = Date.distantPast
    private static var listening = false
    private static var watchedDevice = AudioDeviceID(0)
    private static let invalidate: AudioObjectPropertyListenerBlock = { _, _ in SystemVolume.cached = nil }

    private static var watchedAddresses: [AudioObjectPropertyAddress] {
        var a = [AudioObjectPropertyAddress(mSelector: virtualMainVolume, mScope: output, mElement: 0)]
        for el: UInt32 in [0, 1, 2] {
            a.append(AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: output, mElement: el))
            a.append(AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibels, mScope: output, mElement: el))
            a.append(AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: output, mElement: el))
        }
        return a
    }

    private static func startListening() {
        guard !listening else { return }
        listening = true
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main) { _, _ in
            SystemVolume.cached = nil
            SystemVolume.watchDevice()
        }
        watchDevice()
    }

    /// Listens for volume and mute changes on the current output device.
    private static func watchDevice() {
        if watchedDevice != 0 {
            for addr in watchedAddresses {
                var a = addr
                AudioObjectRemovePropertyListenerBlock(watchedDevice, &a, DispatchQueue.main, invalidate)
            }
        }
        watchedDevice = defaultOutputDevice() ?? 0
        guard watchedDevice != 0 else { return }
        for addr in watchedAddresses {
            var a = addr
            if AudioObjectHasProperty(watchedDevice, &a) {
                AudioObjectAddPropertyListenerBlock(watchedDevice, &a, DispatchQueue.main, invalidate)
            }
        }
    }

    /// The lowest Mac volume, in volume-key bars out of 16, at which a click at `gain`
    /// (fraction of full scale at full Mac volume) can still be held steady. nil = unknown.
    static func lowestSteadyBars(gain: Float) -> Int? {
        guard gain > 0, gain < 1, let dev = defaultOutputDevice(), let (el, r) = curveElement(dev) else { return gain >= 1 ? 16 : nil }
        let headroom = -20 * log10f(gain)                 // dB the app can make up for
        var v = Float32(max(Float(r.mMinimum), Float(r.mMaximum) - headroom))
        guard float(dev, kAudioDevicePropertyVolumeDecibelsToScalar, el, &v) else { return nil }
        return min(16, max(0, Int((v * 16).rounded(.up))))
    }
}

// SYNTH BEGIN
enum ClickStyle: String, CaseIterable {
    case macbookPro, tick
    var title: String {
        switch self {
        case .macbookPro: return "MacBook Pro (recorded)"
        case .tick:       return "Classic tick"
        }
    }

    /// Loudness matching: the gain that makes this style sound as loud as the classic tick
    /// at the same menu level. Below 1 means the style is louder per unit of signal, so it
    /// needs less boost and keeps more room to cancel out the Mac's volume.
    var loudnessGain: Float {
        switch self {
        case .macbookPro: return 0.62
        case .tick:       return 1.0
        }
    }
}

// Generates the click sounds once, as raw samples. Press sounds peak at full scale,
// release sounds are quieter.
enum Synth {
    /// Set to the output device's own rate before generating, so macOS never has to convert.
    static var sampleRate = 44100.0

    static func click(_ style: ClickStyle, release: Bool) -> [Float] {
        switch style {
        case .macbookPro: return Recorded.samples(release: release)
        case .tick:       return tick(release: release)
        }
    }

    // The original sound: a fast-decaying blend of noise and a high tone.
    private static func tick(release: Bool) -> [Float] {
        let sr = sampleRate
        let freq = release ? 3400.0 : 2600.0, decay = release ? 0.0012 : 0.0018
        let n = Int(sr * (release ? 0.010 : 0.015))
        var out = [Float](repeating: 0, count: n)
        var seed: UInt32 = 12345
        for i in 0..<n {
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(Int32(bitPattern: seed)) / Double(Int32.max)
            let t = Double(i) / sr
            out[i] = Float((0.45 * noise + 0.55 * sin(2 * .pi * freq * t)) * exp(-t / decay))
        }
        return normalise(out, peak: release ? 0.45 : 1.0)
    }

    private static func normalise(_ s: [Float], peak: Float) -> [Float] {
        let m = s.map { abs($0) }.max() ?? 0
        return m > 0 ? s.map { $0 / m * peak } : s
    }
}
// SYNTH END

// The "MacBook Pro (recorded)" sound: a real MacBook Pro trackpad press and release.
// Source: BigSoundBank sound no. 1738 "MacBook Pro trackpad, single click" by Joseph Sardin,
// released as CC0 (public domain): https://bigsoundbank.com/macbook-pro-trackpad-single-click-s1738.html
// Only the waveform is kept here, as numbers (16-bit samples at 48 kHz, 60 ms each, base64):
// the press and the release were cut out of the recording, given a short fade-out, and scaled
// so the press peaks at full scale and the release keeps its original 40% of that.
// The app contains and plays no audio file.
enum Recorded {
    private static let rate = 48000.0
    private static let press = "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KABFAFAAQwA8AFIAhgBOANn/wv/d//r/SwBtAJcAkgBRAEUApAC6AKsArwCRALgAoQBLAPv/0v+o/0f/LP+B/5v/9//f/9D/lP+U/73/8/8dACsARgA2AA4ACADl/7X/r/+0/4f/ev95/63/sf+a/5b/s//D/9//2P/3//3/IwDm/7n/5f/7/wQABwAoAE8AMwA6AD4AbQBzAJYAVwB3AHQAOQAGAPj/6P/e/8T/5P/5/x0ALQBEAFoAQwAkACUAWAAmAB8ANAAKAOj/qv+I/4j/lf+w/3v/QP9p/5T/Zf9c/4T/n/+w/6f/sP+V/5b/vP/G/6z/mf+2/6H/n/9z/3P/ef9+/3r/c/+I/43/kP+//8//rP+f/6n/0P/Y/7X/q/+E/2r/Z/9n/03/Of9X/2f/WP9b/4r/nf/D/8X/oP+q/47/l/+X/5n/ev+O/2//gP/M/7D/yf+q/7P/1//z/wcAMgAnAAwACgAXACAAIwAXABQAFAAGADcAVQBnAD4ATAA8AF8ATAArAFUASgBJADsAPQAhAA0ALQBFAB4AEgAnAGMAVwA5AD8AVgBoAF0AVgBVAFoAQwAhABsAHwAuADwANQAwABAAIABAAEYANAAwAEMAPQA1ACsACgD1/wcAKgAuABYA8v/p/wEAFQD6//n/FQA0AEkAQwAvAA8AIQAvACEAAgAAABkAOQAnABsAJgBGAEEATQBFAFIAXQBZAEwAVgBYADIATAB0AGwAYgBoAGgAZgBEAEIAXwBYAFUATgBMAEsATABFAEIAQwBAADkAOgA2ABwAEgATADIAPgArADAAQwBHADoAGQAbADwAVQA7ADQANwA0ADEAJwAiACYAMgA4ADoARQA4ADUAJAAwAC0AFwA2ADcAKAAQAPz/AAAHAAAABwDs//P/7f/l/+n/2//W/9P/7f/w//H/6P/q//r/9P/i/8v/1v/c/9//4P/n/+n/7P/l/9j/4f/Z/9n/yv/N/9L/0P/H/8f/xf/H/8v/z//N/8z/zv/L/9z/5P/l/+f/7v/0//X/+v/7//H/9f/7//H/6f/z//r/AQACAA0ACQAGABsADgAGAPv/+v/8//3/+P/2//7/CgADAPz/+P8HAAIA/v/6//z/+//9//v/9f/y//X/+/8AAPv/+f/1//n/+P/z//b/+//4//////////7/+f/x//H/8f/3//f/+v/6//3//v/9//7/+//5//3/+//2//j/+f////r//f/+////+//8////+//8//r//P///wEABAAFAP//AQAEAAQABQACAAUAAQADAP7//v/9//7////9//n/9v/6//7///////z/AAACAAIA/v/8//3//P/6//f/9//4//v//f/8//j/+v/8/wAAAQD+//7///8BAAEA/P/7//7///8AAAAA//8CAAIAAQAAAP//AAACAAMAAQD/////AQAAAP3//f///wAAAAD//wAAAQACAAEAAQAAAAAAAAAAAP///v/+///////+//////8AAAEAAQAAAAAAAAAAAAAA/////wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    private static let release = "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cQBmAGAAYgBVAGAAWABHAC8AKQAqADUAOgA6AE8ALgAaABgAAgAYACwAHQA0ADkAHAD+//7/9//3/+T/1v/f/7z/w/+Z/6n/lf+c/5b/rv/A/7f/yP/A/8j/wf+y/97/9P/o//D/+v/9/9L/pP+9/7P/vf+4/8T/sf+4/63/mf+t/7v/p/+0/8D/r/+9/9D/1f/D/8n/0P/a/+z/5//I/8//xv+9/8b/0//P/7n/vP/F/6r/uf/A/7j/u/+0/8z/3P/t/93/6P/l//L/BwAbAAIA7P/g//b/+v/4/+3/+f8IAP/////y/9//6P/9//X/8v/2//D/+f/s//P/6f/5//T/9v/s/+z/5//w//v/5f/b/9n/4v/Z/+z/5v/n/+T/8f/T/8X/yv+//8n/zf/e/9n/0P/G/8z/zf/L/9L/3//c/9v/6v/j/+j/4v/8//P/+P/u//b//P/y//z/9P/r/+r/6v/u/+3/6f/l/+f/8//t//D/7v/s//L/4v/i/93/6//u//X/5v/u/+j/7//r/+j/9//v//D/6//y//X/6v/n//z/+v/0/wQACwAZAAkACgAUABEAFwAbACYAHQAdACkAKAAbAB8AIgAaABsAIwAlACUAHQANAAQABwAMAAUADgAQABEAFQAOABQAGwAbAA8ADgAMABAAHwAbABYAGQApACQAFAAIAAIADQAQAAoAEQASAAkADwAOAAYA/v8EAAkACgAFAP//AgACAA8AEwAQABIAEwASABAACwALAA0AEgAHABQAEwAeABsAHwAqACUAHAAcABcAFAAWAB8AGgAdAA0ACwAOABgAFAATABQAGgAaABYAEQALAAkADQAUAAwAFQAUABcACgALAAkAEAAJAAYACAAJAA4AEgAVAA0ADwATABgAFAAPAAwADgAHAAoACQANAAYACwAOAAwADAANAA8ACgAIAAMACAARABMACAAIAAQA/f///wAA+//9//z//f8AAAgABwAJAAUACgAJAA0ACwAMAAwADQASAA8AEAAQABMACQAGAAcAAwACAAcABgABAAIAAQAAAAUAAwADAP7/AAAAAPz/AAAEAAcABAAFAAUAAwAEAAMAAAD+//7////+/wAAAQAGAAMAAQD/////AgD//wEAAAACAPz/AQAAAAEAAAABAP7//f/6//7//v/9//7/+//5//n//f/+//n/+v/4//b/+v/+//7//f/7//3/AQAAAAAA+//+///////9//z//v////7//v///////f/9//3//v/9//7//f/9//3//P/8//z/+//9//z//P/8//v//P/9//z//f/7//v/+//6//r/+v/7//v/+//8//z//f/+//3//f/9//z//P/8//3//f/+//7////+////AAD//wAAAAAAAAEAAAAAAP////8AAAAA/////wAA/////wAAAAABAAEAAQABAAAAAAAAAAAAAAAAAAAA//8AAAAA//////////////////8AAAAAAAAAAP//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

    static func samples(release isRelease: Bool) -> [Float] {
        guard let data = Data(base64Encoded: isRelease ? release : press) else { return [] }
        let src: [Float] = data.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32767 }
        }
        return resample(src, to: Synth.sampleRate)
    }

    /// Converts from 48 kHz to the output device's rate (linear interpolation), so macOS never has to.
    private static func resample(_ s: [Float], to target: Double) -> [Float] {
        guard target > 0, abs(target - rate) > 0.5, s.count > 1 else { return s }
        let n = Int(Double(s.count) * target / rate)
        let step = rate / target
        return (0..<n).map { i in
            let pos = Double(i) * step
            let j = min(Int(pos), s.count - 2)
            let f = Float(pos - Double(j))
            return s[j] * (1 - f) + s[j + 1] * f
        }
    }
}

final class ClickPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var format = AVAudioFormat(standardFormatWithSampleRate: Synth.sampleRate, channels: 1)!
    private var downBuffer: AVAudioPCMBuffer!
    private var upBuffer: AVAudioPCMBuffer!
    private var idleCheckScheduled = false
    private var lastActivity = Date.distantPast
    private let idleSeconds = 20.0
    private var silence: AVAudioPCMBuffer!
    /// Loudness chosen in the menu, as a fraction of full scale with the Mac's volume at maximum.
    var level: Float = 0.12
    var style: ClickStyle = .macbookPro { didSet { loadSounds() } }

    /// Called when the audio goes to sleep (so the app can start watching for pointer movement).
    var onSleep: (() -> Void)?

    init() {
        engine.attach(player)
        configure()
        engine.prepare()
        // Output device changed (headphones etc.): the engine stops; reconnect so the next click
        // restarts it, regenerating the sounds if the new device runs at a different rate.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.configure()
        }
    }

    /// Matches the sounds to the output device's sample rate and connects the player.
    private func configure() {
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let newRate = rate > 8000 ? rate : 44100
        if newRate != Synth.sampleRate || downBuffer == nil {
            Synth.sampleRate = newRate
            format = AVAudioFormat(standardFormatWithSampleRate: newRate, channels: 1)!
            loadSounds()
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    private func loadSounds() {
        // 60 ms of silence, played first when the audio wakes up, so the speaker hardware is
        // fully running before the click itself starts (otherwise its start can be cut off).
        silence = buffer([Float](repeating: 0, count: Int(Synth.sampleRate * 0.060)))
        downBuffer = buffer(Synth.click(style, release: false))
        upBuffer   = buffer(Synth.click(style, release: true))
    }

    private func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buf.frameLength = AVAudioFrameCount(samples.count)
        let p = buf.floatChannelData![0]
        for (i, s) in samples.enumerated() { p[i] = s }
        return buf
    }

    func playDown() { play(downBuffer) }
    func playUp()   { play(upBuffer) }

    /// Starts the audio if it is asleep. Returns true if it had to be woken up.
    @discardableResult
    private func wake() -> Bool {
        lastActivity = Date()
        scheduleIdleCheck()
        if engine.isRunning && player.isPlaying { return false }
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }
        if !player.isPlaying { player.play() }
        player.scheduleBuffer(silence, at: nil, options: [], completionHandler: nil)
        return true
    }

    /// Called on the first pointer movement or scroll while the audio is asleep: wakes it
    /// before the click comes, so the first click after typing plays in full and on time.
    func prepare() { wake() }

    private func play(_ b: AVAudioPCMBuffer) {
        wake()
        // Cancel out the Mac's volume setting so only the app's own level decides loudness.
        // The same code path is used for every sound style.
        player.volume = min(1, level * style.loudnessGain * SystemVolume.attenuation())
        // Queue, never interrupt: a release must not cut off a press that is still playing.
        player.scheduleBuffer(b, at: nil, options: [], completionHandler: nil)
    }

    // Switch the audio engine off after a quiet spell (no clicks or pointer movement) so it
    // costs nothing while idle. One check at a time; it re-arms itself while there is activity.
    private func scheduleIdleCheck() {
        guard !idleCheckScheduled else { return }
        idleCheckScheduled = true
        let wait = max(1, idleSeconds - Date().timeIntervalSince(lastActivity))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self = self else { return }
            self.idleCheckScheduled = false
            if Date().timeIntervalSince(self.lastActivity) >= self.idleSeconds {
                self.player.stop()
                self.engine.pause()
                self.onSleep?()
            } else {
                self.scheduleIdleCheck()
            }
        }
    }
}

// "Open at login" via a per-user LaunchAgent: works on Big Sur and every later macOS.
enum LoginItem {
    static let label = Bundle.main.bundleIdentifier ?? "com.trackpadclick.app"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func setEnabled(_ on: Bool) throws {
        if on {
            guard let exe = Bundle.main.executablePath else { return }
            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [exe],
                "RunAtLoad": true,
                "ProcessType": "Interactive",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: plistURL)
        } else if isEnabled {
            try FileManager.default.removeItem(at: plistURL)
        }
    }

    /// Removes login entries left by earlier versions under a different name that start this same
    /// app, so it is never started twice at login. If one was found, "Open at login" stays on.
    static func tidyUp() {
        guard let exe = Bundle.main.executablePath else { return }
        let dir = plistURL.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var found = false
        for f in files where f.pathExtension == "plist" && f != plistURL {
            guard let data = try? Data(contentsOf: f),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let args = dict["ProgramArguments"] as? [String], args.first == exe else { continue }
            if (try? FileManager.default.removeItem(at: f)) != nil { found = true }
        }
        if found && !isEnabled { try? setEnabled(true) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var steadyInfo: NSMenuItem?
    private let clicker = ClickPlayer()
    private var monitors: [Any] = []
    private let d = UserDefaults.standard

    // Levels are fractions of full scale with the Mac's volume at maximum. v1.5: each step is
    // half as loud as in v1.4 (6 dB), which doubles the room the app has to cancel out a lowered
    // Mac volume, so the click stays steady down to a much lower Mac volume.
    private let levels: [(String, Float)] = [("1 – Very soft", 0.008), ("2 – Soft", 0.015), ("3 – Medium", 0.03),
                                             ("4 – Loud", 0.06), ("5 – Very loud", 0.12)]
    private let oldLevels: [Float] = [0.03, 0.06, 0.12, 0.25, 0.5]   // v1.2–v1.4 values, for migration

    private var enabled: Bool { get { d.object(forKey: "enabled") as? Bool ?? true } set { d.set(newValue, forKey: "enabled") } }
    private var releaseSound: Bool { get { d.object(forKey: "release") as? Bool ?? true } set { d.set(newValue, forKey: "release") } }
    /// Chosen step (0...4). Migrates the v1.4 setting (stored as a level value) to the same-named step.
    private var levelStep: Int {
        get {
            if let i = d.object(forKey: "levelStep") as? Int { return min(max(i, 0), levels.count - 1) }
            if let old = d.object(forKey: "level") as? Float,
               let i = oldLevels.indices.min(by: { abs(oldLevels[$0] - old) < abs(oldLevels[$1] - old) }) { return i }
            return 2
        }
        set { d.set(newValue, forKey: "levelStep") }
    }
    private var level: Float { levels[levelStep].1 }
    private var style: ClickStyle {
        // Anyone who had the removed "Mac trackpad (haptic)" sound selected gets the recorded one.
        get { ClickStyle(rawValue: d.string(forKey: "style") ?? "") ?? .macbookPro }
        set { d.set(newValue.rawValue, forKey: "style") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Only one copy at a time (e.g. started at login and again by hand).
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }
        LoginItem.tidyUp()
        clicker.level = level
        clicker.style = style
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        buildMenu()
        updateIcon()
        installMonitors()
    }

    private func installMonitors() {
        let downMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let upMask: NSEvent.EventTypeMask = [.leftMouseUp, .rightMouseUp, .otherMouseUp]
        // Clicks in other apps
        if let m = NSEvent.addGlobalMonitorForEvents(matching: downMask, handler: { [weak self] _ in self?.down() }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: upMask, handler: { [weak self] _ in self?.up() }) { monitors.append(m) }
        // Clicks on this app's own menu
        if let m = NSEvent.addLocalMonitorForEvents(matching: downMask, handler: { [weak self] e in self?.down(); return e }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: upMask, handler: { [weak self] e in self?.up(); return e }) { monitors.append(m) }
        // Pointer movement wakes the audio before the click arrives. v1.8: watched only while the
        // audio is asleep, and only until the first movement, instead of every movement all the time.
        clicker.onSleep = { [weak self] in self?.watchMovement() }
        watchMovement()
    }

    private var moveMonitors: [Any] = []

    private func watchMovement() {
        guard moveMonitors.isEmpty else { return }
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved, .scrollWheel, .leftMouseDragged, .rightMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moveMask, handler: { [weak self] _ in self?.moved() }) { moveMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moveMask, handler: { [weak self] e in self?.moved(); return e }) { moveMonitors.append(m) }
    }

    private func moved() {
        guard !moveMonitors.isEmpty else { return }
        let ms = moveMonitors
        moveMonitors = []
        DispatchQueue.main.async { ms.forEach { NSEvent.removeMonitor($0) } }   // not from inside the handler
        if enabled { clicker.prepare() }
    }

    private func down() { if enabled { clicker.playDown() } }
    private func up() { if enabled && releaseSound { clicker.playUp() } }

    private func updateIcon() {
        let name = enabled ? "cursorarrow.click.2" : "cursorarrow.slash"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "TrackpadClick")
        img?.isTemplate = true
        statusItem.button?.image = img
        if img == nil { statusItem.button?.title = enabled ? "◉" : "○" }
    }

    private func buildMenu() {
        let m = NSMenu()
        let en = NSMenuItem(title: "Click sound ON", action: #selector(toggleEnabled), keyEquivalent: "")
        en.state = enabled ? .on : .off
        m.addItem(en)
        let rel = NSMenuItem(title: "Also click on release", action: #selector(toggleRelease), keyEquivalent: "")
        rel.state = releaseSound ? .on : .off
        m.addItem(rel)
        m.addItem(.separator())
        let snd = NSMenuItem(title: "Sound", action: nil, keyEquivalent: "")
        let sm = NSMenu()
        for s in ClickStyle.allCases {
            let it = NSMenuItem(title: s.title, action: #selector(setStyle(_:)), keyEquivalent: "")
            it.representedObject = s.rawValue
            it.state = s == style ? .on : .off
            it.target = self
            sm.addItem(it)
        }
        snd.submenu = sm
        m.addItem(snd)
        let vol = NSMenuItem(title: "Click volume (ignores Mac volume)", action: nil, keyEquivalent: "")
        let vm = NSMenu()
        for (i, (title, _)) in levels.enumerated() {
            let it = NSMenuItem(title: title, action: #selector(setLevel(_:)), keyEquivalent: "")
            it.representedObject = i
            it.state = i == levelStep ? .on : .off
            it.target = self
            vm.addItem(it)
        }
        vm.addItem(.separator())
        let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        info.isEnabled = false
        vm.addItem(info)
        steadyInfo = info
        updateSteadyInfo()
        vol.submenu = vm
        m.addItem(vol)
        m.addItem(NSMenuItem(title: "Test sound", action: #selector(testSound), keyEquivalent: ""))
        m.addItem(.separator())
        let li = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        li.state = LoginItem.isEnabled ? .on : .off
        m.addItem(li)
        m.addItem(NSMenuItem(title: "Quit TrackpadClick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for it in m.items where it.action != #selector(NSApplication.terminate(_:)) { it.target = self }
        m.delegate = self
        statusItem.menu = m
    }

    // The Mac volume may have changed since the menu was built: refresh the info line on open.
    func menuWillOpen(_ menu: NSMenu) { updateSteadyInfo() }

    /// Tells the user down to which Mac volume the click can be held steady at the chosen level.
    private func updateSteadyInfo() {
        guard let info = steadyInfo else { return }
        if SystemVolume.isMuted() {
            info.title = "Mac is muted: no click sound"
            return
        }
        let gain = level * style.loudnessGain
        guard let bars = SystemVolume.lowestSteadyBars(gain: gain) else {
            info.title = "Stays steady at any Mac volume"
            return
        }
        let now = SystemVolume.dbBelowMax().map { $0.db } ?? 0
        let steadyNow = gain * powf(10, now / 20) <= 1
        info.title = bars <= 1
            ? "Stays steady at any Mac volume"
            : (steadyNow ? "Steady while Mac volume ≥ \(bars) of 16 bars"
                         : "Mac volume below \(bars) of 16 bars: click quieter. Pick a lower level")
    }

    @objc private func toggleEnabled() { enabled.toggle(); updateIcon(); buildMenu() }
    @objc private func toggleRelease() { releaseSound.toggle(); buildMenu() }
    @objc private func setLevel(_ s: NSMenuItem) {
        guard let i = s.representedObject as? Int else { return }
        levelStep = i; clicker.level = level; buildMenu(); clicker.playDown()
    }
    @objc private func setStyle(_ s: NSMenuItem) {
        guard let raw = s.representedObject as? String, let v = ClickStyle(rawValue: raw) else { return }
        style = v; clicker.style = v; buildMenu(); testSound()
    }
    @objc private func testSound() {
        clicker.playDown()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.clicker.playUp() }
    }
    @objc private func toggleLogin() {
        do { try LoginItem.setEnabled(!LoginItem.isEnabled) }
        catch {
            let a = NSAlert()
            a.messageText = "Could not change Open at login"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
        buildMenu()
    }
}

// Diagnostics: `TrackpadClick --volume-report` prints what the app reads from the Mac's volume and exits.
if CommandLine.arguments.contains("--volume-report") {
    let r = SystemVolume.dbBelowMax()
    print("Output device:", SystemVolume.defaultOutputDevice().map { String($0) } ?? "none")
    print("Muted:", SystemVolume.isMuted())
    print("Mac volume below max:", r.map { String(format: "%.1f dB (from %@)", $0.db, $0.source) } ?? "unknown")
    print("Cancel-out factor:", SystemVolume.attenuation())
    for (name, g) in [("Very soft", 0.008), ("Soft", 0.015), ("Medium", 0.03), ("Loud", 0.06), ("Very loud", 0.12)] as [(String, Float)] {
        print("  \(name): steady down to", SystemVolume.lowestSteadyBars(gain: g * ClickStyle.macbookPro.loudnessGain).map { "\($0)/16 bars" } ?? "unknown")
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
