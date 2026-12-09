module main

@[heap]
struct LocalVodClockTrace {
	elapsed bool
mut:
	started bool
	ticks []LocalVodClockTick
	draws []LocalVodClockDraw
}

struct LocalVodClockTick {
	at u64
	read i64
	frames int
	eligible_ns u64
}

struct LocalVodClockDraw {
	at u64
	read i64
}
