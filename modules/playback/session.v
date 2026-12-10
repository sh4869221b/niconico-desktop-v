module playback

pub struct Status {
pub:
	position f64
	duration f64
	ready bool
	paused bool
	seeking bool
	seek_pending bool
	ended bool
	audio bool
	video bool
	warp bool
	gpu_probe_readback bool
	gpu_probe_requested bool
	width int
	height int
	error_code int
	extended_error u32
	failure string
}

pub interface Session {
	status() Status
mut:
	play() !
	pause() !
	seek(seconds f64) !
	set_volume(level f64) !
	frame(mut rgba []u8) !VideoTick
	close()
}

pub const preview_width = 640
pub const preview_height = 360

pub struct VideoTick {
pub:
	available bool
	pts i64
}
