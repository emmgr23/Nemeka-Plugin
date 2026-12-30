"""The notes, played by the instruments of the Mac into a file. One file per track of the song, so the switches still work."""

import AVFoundation as av
import CoreAudio  # noqa: F401  (its types are needed by the engine)
import mido
from Foundation import NSURL

RATE = 44100


def render(midi, to, wanted):
    """Plays the parts `wanted(name)` says yes to. False when there is none."""
    m = mido.MidiFile(str(midi))
    tempo, events = 500000, []
    for t in m.tracks:
        for x in t:
            if x.type == "set_tempo":
                tempo = x.tempo
                break
    per, last = tempo / 1e6 / m.ticks_per_beat, 0
    for t in m.tracks:
        if any(x.type == "note_on" for x in t) and not wanted(t.name):
            continue
        now = 0
        for x in t:
            now += x.time
            if x.type in ("note_on", "note_off", "program_change", "control_change"):
                events.append((round(now * per * RATE), {"program_change": 0, "control_change": 1, "note_off": 2}.get(x.type, 2) if x.type != "note_on" else (3 if x.velocity else 2), x))
                last = max(last, events[-1][0])
    if not any(k == 3 for _, k, _ in events):
        return False
    events.sort(key=lambda e: e[:2])
    form = av.AVAudioFormat.alloc().initStandardFormatWithSampleRate_channels_(RATE, 2)
    engine = av.AVAudioEngine.alloc().init()
    ok, why = engine.enableManualRenderingMode_format_maximumFrameCount_error_(av.AVAudioEngineManualRenderingModeOffline, form, 4096, None)
    if not ok:
        raise RuntimeError(str(why))
    # The synthesiser of the Mac, sixteen instruments at once.
    band = av.AVAudioUnitMIDIInstrument.alloc().initWithAudioComponentDescription_((0x61756D75, 0x646C7320, 0x6170706C, 0, 0))
    engine.attachNode_(band)
    engine.connect_to_format_(band, engine.mainMixerNode(), form)
    ok, why = engine.startAndReturnError_(None)
    if not ok:
        raise RuntimeError(str(why))
    half = to.with_name("." + to.name)
    half.unlink(missing_ok=True)
    settings = {av.AVFormatIDKey: 0x6C70636D, av.AVSampleRateKey: float(RATE), av.AVNumberOfChannelsKey: 2, av.AVLinearPCMBitDepthKey: 16, av.AVLinearPCMIsFloatKey: False}
    out, why = av.AVAudioFile.alloc().initForWriting_settings_error_(NSURL.fileURLWithPath_(str(half)), settings, None)
    buffer = av.AVAudioPCMBuffer.alloc().initWithPCMFormat_frameCapacity_(engine.manualRenderingFormat(), 4096)
    at = 0

    def until(end):
        nonlocal at
        while at < end:
            n = min(4096, end - at)
            engine.renderOffline_toBuffer_error_(n, buffer, None)
            out.writeFromBuffer_error_(buffer, None)
            at += n
    for when, kind, x in events:
        until(when)
        if kind == 0:
            band.sendProgramChange_onChannel_(x.program, x.channel)
        elif kind == 1:
            band.sendController_withValue_onChannel_(x.control, x.value, x.channel)
        elif kind == 2:
            band.stopNote_onChannel_(x.note, x.channel)
        else:
            band.startNote_withVelocity_onChannel_(x.note, x.velocity, x.channel)
    until(last + RATE)
    engine.stop()
    del out
    half.replace(to)
    return True
