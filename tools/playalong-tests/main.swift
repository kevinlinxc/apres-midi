// Logic checks for playalong mode, run on the Mac (see README): the song clock, note matching,
// and that a recording survives a round trip through a MIDI file.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok   " : "FAIL ", what)
    if !ok { failures += 1 }
}
func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.002) -> Bool { abs(a - b) <= tolerance }
func note(_ pitch: UInt8, _ start: Double, _ duration: Double = 0.4) -> SongNote {
    SongNote(note: pitch, velocity: 80, start: start, duration: duration, track: 0)
}
func song(_ notes: [SongNote]) -> Song { Song(title: "Test", notes: notes, trackCount: 1) }
func run(_ engine: inout PlayalongEngine, to time: Double, rate: Double = 1, waiting: Bool = false) {
    for _ in 0..<100_000 where engine.playhead < time {
        let before = engine.playhead
        engine.advance(by: min(1.0 / 90, (time - before) / rate + 1e-9), rate: rate, waiting: waiting)
        if engine.playhead == before { return }
    }
}

// Streaming: right notes hit, late ones missed, the song never stops.
var e = PlayalongEngine(song: song([note(60, 0), note(64, 0), note(67, 1)]))
check(near(e.playhead, -4), "count-in is two bars of 4/4 at 120")
check(e.play(60, rate: 1, waiting: false) == nil, "nothing is due during the count-in")
run(&e, to: 0.1)
check(e.play(61, rate: 1, waiting: false) == nil, "wrong key isn't matched")
check(e.play(60, rate: 1, waiting: false) == 0, "right key is matched")
check(e.play(60, rate: 1, waiting: false) == nil, "a note only counts once")
run(&e, to: 2)
check(e.hits == 1 && e.misses == 2, "unplayed notes are missed and the song carries on")

// Waiting: stops at the chord until every note of it is played, early notes count.
e = PlayalongEngine(song: song([note(60, 0), note(64, 0), note(67, 1)]))
run(&e, to: 5, waiting: true)
check(e.playhead == 0, "waits at the first chord")
_ = e.play(60, rate: 1, waiting: true)
run(&e, to: 5, waiting: true)
check(e.playhead == 0, "still waits with half the chord played")
_ = e.play(64, rate: 1, waiting: true)
run(&e, to: 0.8, waiting: true)
check(e.play(67, rate: 1, waiting: true) == 2, "a slightly early note counts")
run(&e, to: 3, waiting: true)
check(near(e.playhead, 3) && e.misses == 0 && e.hits == 3, "then carries on without a stop")

// Half speed: twice as long, and the timing window stays the same in real time.
e = PlayalongEngine(song: song([note(60, 0)]))
e.advance(by: 2, rate: 0.5, waiting: false)
check(near(e.playhead, -3), "half speed moves half as far")
run(&e, to: -0.2, rate: 0.5)
check(e.play(60, rate: 0.5, waiting: false) == nil, "0.4 s early is too early at half speed")

// Repeated notes: the nearest one is matched, not an old missed one.
e = PlayalongEngine(song: song([note(60, 0, 0.1), note(60, 0.2, 0.1)]))
run(&e, to: 0.2)
check(e.play(60, rate: 1, waiting: false) == 1, "repeated notes match the nearest")

// One piano: shared keys merge, overlaps are trimmed, out-of-range notes go.
let playable = PlayalongEngine.playable([note(60, 0, 1), note(60, 0.01, 2), note(60, 1.5, 1), note(10, 0), note(120, 0)])
check(playable.count == 2 && near(playable[0].end, 1.47), "notes fit one piano")
check(PlayalongEngine(song: song([])).length == 0, "an empty song is harmless")

// Recording: clock, pedal, pause and round trip.
var r = TakeRecorder()
r.record(.controlChange(controller: 64, value: 90), at: 0)
r.record(.noteOn(note: 50, velocity: 50), at: 0)
check(r.entries.isEmpty, "nothing is recorded before the song starts")
r.resume(at: 0)
r.record(.noteOn(note: 60, velocity: 33), at: 1)
r.record(.noteOff(note: 60), at: 1.5)
r.record(.controlChange(controller: 64, value: 90), at: 1.5)
r.record(.noteOn(note: 62, velocity: 101), at: 2)
r.pause(at: 2.25)
r.record(.noteOff(note: 62), at: 2.25)
r.record(.noteOn(note: 63, velocity: 70), at: 2.25)
r.resume(at: 2.25)
r.record(.noteOn(note: 64, velocity: 70), at: 3)
r.pause(at: 3.5)
let ons = r.entries.filter { if case .noteOn = $0.event { true } else { false } }.count
let offs = r.entries.filter { if case .noteOff = $0.event { true } else { false } }.count
check(ons == 3 && offs == 3 && r.noteCount == 3, "every note on has a note off, paused notes left out")
check(r.entries.filter { $0.event == .controlChange(controller: 64, value: 90) }.count == 2, "a held pedal comes back after a pause, once")

let signature = TimeSignature(numerator: 9, denominatorPower: 3)
let data = MIDIFileWriter.data(r.entries, title: "Après", bpm: 73, timeSignature: signature)
do {
    let back = try MIDIFileParser.parse(data, title: "Après")
    check(back.notes.map(\.note) == [60, 62, 64] && back.notes.map(\.velocity) == [33, 101, 70], "round trip keeps notes and velocities")
    check(near(back.notes[0].start, 1) && near(back.notes[0].duration, 0.5) && near(back.notes[2].start, 3), "round trip keeps timing")
    check(near(back.initialBPM, 73, 0.01) && back.timeSignature == signature, "round trip keeps tempo and time signature")
} catch { check(false, "round trip parses: \(error)") }
if CommandLine.arguments.count > 1 { try data.write(to: URL(filePath: CommandLine.arguments[1])) }

// Every MIDI file given parses into something playable, and a perfect performance hits everything.
for path in CommandLine.arguments.dropFirst(2) {
    let s = try MIDIFileParser.load(url: URL(filePath: path))
    var engine = PlayalongEngine(song: s)
    for index in engine.notes.indices {
        run(&engine, to: engine.notes[index].start)
        _ = engine.play(engine.notes[index].note, rate: 1, waiting: false)
    }
    check(!engine.notes.isEmpty && engine.hits == engine.notes.count,
          "\(s.title): \(engine.hits)/\(engine.notes.count) notes, \(s.trackCount) tracks, \(Int(s.length)) s, main \(s.mainBPM) initial \(s.initialBPM) BPM, \(s.timeSignature.numerator)/\(1 << s.timeSignature.denominatorPower)")
}
print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
