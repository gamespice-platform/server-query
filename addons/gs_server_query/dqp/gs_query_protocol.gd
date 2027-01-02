class_name GSQueryProtocol
extends GSSimQueryProtocol

## The dot query protocol (DQP) wire format: a fixed little-endian header, then JSON (optionally gzip).
## Header: magic "DQP1"(4) type(1) flags(1) txn(4) response id(4) fragment count(2) index(2) cookie(8).
## The magic differs from A2S's FF FF FF FF so one UDP socket can serve both.

const MAGIC := "DQP1"
const MAGIC_BYTES := 4
const HEADER_BYTES := 26

## Bumped only for an incompatible header change. The JSON body is versioned by
## its own [code]rev[/code] and by fields simply appearing.
const VERSION := 1

## Requests.
const TYPE_QUERY := 0x01
const TYPE_CHALLENGE_REQUEST := 0x02
const TYPE_PING := 0x03

## Responses. The high bit is set on every one of them, so a listener can tell a
## request from a reflected response without parsing further.
const TYPE_RESULT := 0x81
const TYPE_CHALLENGE := 0x82
const TYPE_ERROR := 0x83
const TYPE_PONG := 0x84

## The payload of [b]this[/b] packet is gzip-compressed.
const FLAG_GZIP := 1 << 0

## Set on every fragment of a fragmented response, including the first.
const FLAG_FRAGMENTED := 1 << 1

## On a request: the sender can decompress a gzip response.
## Not the same bit as [constant FLAG_GZIP], or a header would not describe itself without knowing its direction.
const FLAG_ACCEPT_GZIP := 1 << 2

## Kept under IPv6's minimum MTU (1280) with header room; an IP-fragmented datagram gets dropped by middleboxes.
const MAX_DATAGRAM := 1200
const MAX_PAYLOAD := MAX_DATAGRAM - HEADER_BYTES

## A response is never allowed to become more than this many datagrams (the amplification ceiling).
const MAX_FRAGMENTS := 16

## Requests are small by construction; anything larger is not one.
const MAX_REQUEST_BYTES := 1024

## Largest response body that can be framed, before compression is considered.
const MAX_RESPONSE_BYTES := MAX_FRAGMENTS * MAX_PAYLOAD

## Cap on a reassembled body, for the client half.
const MAX_BODY_BYTES := 1 << 20


## Builds a request. Used by clients and by the self-test.
static func build_request(
	type: int,
	txn: int,
	challenge: int,
	body: Dictionary = {},
	accept_gzip: bool = true
) -> PackedByteArray:
	var payload := PackedByteArray()
	if not body.is_empty():
		payload = JSON.stringify(body).to_utf8_buffer()

	var flags := FLAG_ACCEPT_GZIP if accept_gzip else 0
	# A request never fragments — build() would happily do it, but a server that
	# reassembled requests would be holding attacker-controlled state.
	return GSSimQueryProtocol.build(type, txn, challenge, payload, flags)[0]


## Reassembles a complete response from its datagrams, in any order, and returns the parsed body.
## Fragments of different responses are rejected rather than blended into a body that parses wrongly.
static func reassemble(fragments: Array) -> GSResult:
	if fragments.is_empty():
		return GSResult.fail(GSError.CODE_PARSE, "No fragments.")

	var first: GSResult = GSSimQueryProtocol.parse(fragments[0] as PackedByteArray)
	if not first.ok:
		return first

	var head: Dictionary = first.value
	var total := int(head["fragment_count"])
	var response_id := int(head["response_id"])

	if total == 1:
		return GSResult.success(head.get("body", {}))

	var chunks: Dictionary = {}
	var flags := 0

	for datagram in fragments:
		# Fragments are parsed with the compression step skipped: the payload is
		# only whole once every fragment is in place, so gunzipping one on its own
		# would fail. parse() is used for the header only.
		var data: PackedByteArray = datagram
		if not GSSimQueryProtocol.looks_like_dqp(data):
			continue
		if int(data.decode_u32(10)) != response_id:
			continue
		if int(data.decode_u16(14)) != total or int(data.decode_u16(16)) >= total:
			continue

		flags = data.decode_u8(5)
		chunks[int(data.decode_u16(16))] = data.slice(HEADER_BYTES)

	if chunks.size() != total:
		return GSResult.fail(
			GSError.CODE_TIMEOUT,
			"Incomplete response: %d of %d fragments." % [chunks.size(), total]
		)

	var payload := PackedByteArray()
	for index in range(total):
		payload.append_array(chunks[index] as PackedByteArray)

	if flags & FLAG_GZIP:
		var inflated := _gunzip(payload)
		if not inflated.ok:
			return inflated
		payload = inflated.value

	var parsed: Variant = JSON.parse_string(payload.get_string_from_utf8())
	if parsed == null or typeof(parsed) != TYPE_DICTIONARY:
		return GSResult.fail(
			GSError.CODE_PARSE, "Reassembled payload is not a JSON object."
		)

	return GSResult.success(parsed as Dictionary)


static func _gunzip(payload: PackedByteArray) -> GSResult:
	if payload.is_empty():
		return GSResult.success(payload)

	# decompress_dynamic rather than decompress: the uncompressed size is not on
	# the wire, and a bound is required so a hostile payload cannot be a zip bomb.
	var inflated := payload.decompress_dynamic(
		MAX_BODY_BYTES, FileAccess.COMPRESSION_GZIP
	)

	if inflated.is_empty():
		return GSResult.fail(
			GSError.CODE_PARSE,
			"Could not decompress the payload.",
			"claimed gzip, %d bytes" % payload.size()
		)

	return GSResult.success(inflated)


static func type_name(type: int) -> String:
	match type:
		TYPE_QUERY: return "query"
		TYPE_CHALLENGE_REQUEST: return "challenge_request"
		TYPE_PING: return "ping"
		TYPE_RESULT: return "result"
		TYPE_CHALLENGE: return "challenge"
		TYPE_ERROR: return "error"
		TYPE_PONG: return "pong"
	return "unknown(%d)" % type
