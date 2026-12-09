extends RefCounted

var socket := WebSocketPeer.new()
var room := ""
var player_name := ""
var joined := false
var closed_reason := ""

var pings: Array[float] = []
var ping := 0.0
var jitter := 0.0
var relay_ping := 0.0
var input_latency := 0.0
var bytes_in := 0
var bytes_out := 0
var messages_in := 0
var messages_out := 0

var _sequence := 0
var _sent_at := {}
var _ping_wait := 0.0

func open(url: String, code: String, wanted_name: String) -> bool:
	room = code
	player_name = wanted_name
	socket.inbound_buffer_size = 262144
	return socket.connect_to_url(url) == OK

func send(data: Dictionary) -> void:
	if socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		var text := JSON.stringify(data)
		socket.send_text(text)
		bytes_out += text.length()
		messages_out += 1

func send_input(move: Vector2i, heading: int, buttons: int) -> void:
	_sequence += 1
	_sent_at[_sequence] = Time.get_ticks_usec()
	if _sent_at.size() > 200:
		_sent_at.erase(_sent_at.keys()[0])
	send({"t": "in", "s": _sequence, "x": move.x, "y": move.y, "h": heading, "b": buttons})

# time from sending an input until a server update that includes it arrives
func acknowledge(sequence: int) -> void:
	if _sent_at.has(sequence):
		var sample: float = (Time.get_ticks_usec() - _sent_at[sequence]) / 1000.0
		input_latency = sample if input_latency == 0.0 else lerpf(input_latency, sample, 0.15)
		for key in _sent_at.keys():
			if key <= sequence:
				_sent_at.erase(key)

func poll(delta: float) -> Array:
	var messages: Array = []
	socket.poll()
	var state := socket.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN:
		if not joined:
			joined = true
			send({"room": room, "name": player_name})
		_ping_wait -= delta
		if _ping_wait <= 0.0:
			_ping_wait = 0.5
			send({"t": "ping", "n": Time.get_ticks_usec()})
			send({"t": "rping", "n": Time.get_ticks_usec()})
		while socket.get_available_packet_count() > 0:
			var packet := socket.get_packet()
			bytes_in += packet.size()
			messages_in += 1
			var data = JSON.parse_string(packet.get_string_from_utf8())
			if typeof(data) != TYPE_DICTIONARY:
				continue
			var kind = data.get("t")
			if kind == "pong" or kind == "rpong":
				var sample: float = (Time.get_ticks_usec() - float(data.get("n", 0))) / 1000.0
				if kind == "rpong":
					relay_ping = sample
					continue
				if not pings.is_empty():
					jitter = lerpf(jitter, absf(sample - ping), 0.15)
				ping = sample
				pings.append(sample)
				if pings.size() > 120:
					pings.remove_at(0)
			else:
				if kind == "s":
					data["bytes"] = packet.size()
				messages.append(data)
	elif state == WebSocketPeer.STATE_CLOSED and closed_reason == "":
		closed_reason = socket.get_close_reason()
		if closed_reason == "":
			closed_reason = "could not reach the server"
	return messages

func close() -> void:
	socket.close()
