module playback

import strconv

pub struct FFmpegGPUProbe {
	ordinal int
	pci string
}

// Only the isolated GUI fixture passes an explicit GPU device to the worker.
pub fn ffmpeg_gpu_probe(ordinal string, pci string) !FFmpegGPUProbe {
	index := strconv.atoi(ordinal) or { return error('Invalid DXGI adapter ordinal.') }
	if index !in 0 .. 32 || ordinal != index.str() || pci.len != 9 || pci[4] != `:` {
		return error('Invalid DXGI adapter identity.')
	}
	for i, digit in pci {
		if i != 4 && !(digit >= `0` && digit <= `9`) && !(digit >= `a` && digit <= `f`) {
			return error('Invalid DXGI adapter identity.')
		}
	}
	return FFmpegGPUProbe{ordinal: index, pci: pci}
}

fn (gpu FFmpegGPUProbe) input_args() []string {
	return ['-init_hw_device', 'd3d11va=decode:${gpu.ordinal}', '-hwaccel', 'd3d11va',
		'-hwaccel_device', 'decode', '-hwaccel_output_format', 'd3d11']
}

const ffmpeg_d3d11_readback = 'format=d3d11,hwdownload,format=nv12'

fn (gpu FFmpegGPUProbe) adapter_verified(log string) bool {
	mut selected := ''
	mut matched := ''
	for raw in log.split_into_lines() {
		line := raw.trim_space()
		if !line.starts_with('[AVHWDeviceContext @ ') || !line.contains('] ') { continue }
		context := line.all_before('] ')
		message := line.all_after('] ')
		if message.starts_with('Selecting d3d11va adapter ') {
			if selected != '' || message != 'Selecting d3d11va adapter ${gpu.ordinal}' { return false }
			selected = context
		}
		if message.starts_with('Using device ') {
			if matched != '' || !message.starts_with('Using device ${gpu.pci} (') { return false }
			matched = context
		}
	}
	return selected != '' && matched == selected
}
