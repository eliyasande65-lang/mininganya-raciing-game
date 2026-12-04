extends RefCounted
## Sound effects made from maths at start-up (no audio files needed).
## Everything is a short looping/one-shot sample played with a pitch change,
## which is much smoother than streaming a live synthesizer.

const RATE := 22050

static var _engine: AudioStreamWAV
static var _crash: AudioStreamWAV
static var _squeal: AudioStreamWAV


static func _to_wav(samples: PackedFloat32Array, loop: bool) -> AudioStreamWAV:
	var n := samples.size()
	var bytes := PackedByteArray()
	bytes.resize(n * 2)
	for i in n:
		bytes.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.stereo = false
	w.data = bytes
	if loop:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = n
	return w


static func _normalize(s: PackedFloat32Array, peak: float) -> void:
	var m := 0.0001
	for v in s:
		m = maxf(m, absf(v))
	var k := peak / m
	for i in s.size():
		s[i] *= k


## A rich engine note. All harmonics fit a whole number of times into the loop,
## so it repeats with no click. Lots of energy at 150 Hz - 2 kHz, so phone
## speakers can actually play it (they cannot reproduce deep bass).
static func engine() -> AudioStreamWAV:
	if _engine != null:
		return _engine
	var period := 270                     # samples per engine cycle (~82 Hz)
	var n := period * 16
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var s := PackedFloat32Array()
	s.resize(n)
	var hiss := 0.0
	for i in n:
		var ph := TAU * float(i) / float(period)
		var v := 0.0
		for h in range(1, 11):
			var amp := 1.0 / pow(float(h), 1.25)
			if h % 2 == 0:
				amp *= 1.2
			v += amp * sin(ph * float(h) + float(h) * 0.9)
		v += 0.9 * sin(ph * 0.5 + 0.4)                 # firing burble
		v *= 0.8 + 0.2 * cos(ph * 0.5 + 1.0)
		hiss = lerpf(hiss, rng.randf_range(-1.0, 1.0), 0.35)
		s[i] = v + hiss * 0.25
	_normalize(s, 1.0)
	for i in n:
		s[i] = tanh(s[i] * 1.8) * 0.92         # soft growl instead of harsh clipping
	_engine = _to_wav(s, true)
	return _engine


static func crash() -> AudioStreamWAV:
	if _crash != null:
		return _crash
	var n := int(RATE * 0.6)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var s := PackedFloat32Array()
	s.resize(n)
	var lp := 0.0
	for i in n:
		var t := float(i) / float(RATE)
		lp = lerpf(lp, rng.randf_range(-1.0, 1.0), 0.55)
		var crunch := lp * exp(-t * 7.0)
		var thump := sin(TAU * 62.0 * t) * exp(-t * 11.0) * 1.3
		var clang := sin(TAU * 410.0 * t) * exp(-t * 18.0) * 0.35
		s[i] = tanh((crunch * 1.4 + thump + clang) * 1.4)
	_normalize(s, 0.95)
	_crash = _to_wav(s, false)
	return _crash


## Tyre squeal: many sine partials at whole-Hz multiples -> loops perfectly.
static func squeal() -> AudioStreamWAV:
	if _squeal != null:
		return _squeal
	var n := RATE / 2                     # 0.5 s loop (22050/2 = 11025 samples)
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var js: Array[int] = []
	var amps: Array[float] = []
	var phs: Array[float] = []
	for k in 28:
		js.append(rng.randi_range(850, 1450))      # j * 2 Hz = 1.7 - 2.9 kHz
		amps.append(rng.randf_range(0.3, 1.0))
		phs.append(rng.randf_range(0.0, TAU))
	var s := PackedFloat32Array()
	s.resize(n)
	for i in n:
		var t := float(i) / float(n)
		var v := 0.0
		for k in js.size():
			v += amps[k] * sin(TAU * float(js[k]) * t + phs[k])
		v *= 0.75 + 0.25 * sin(TAU * 6.0 * t)       # 6 Hz warble
		s[i] = v
	_normalize(s, 0.6)
	_squeal = _to_wav(s, true)
	return _squeal
