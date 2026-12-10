module playback

import strconv

pub struct FFmpegGPUProbe {
	ordinal int
	pci string
}

// Parse the explicitly selected DXGI identity.
pub fn ffmpeg_gpu_probe(ordinal string, pci string) !FFmpegGPUProbe {
	index := strconv.atoi(ordinal) or { return error('DXGI アダプター番号が無効です。') }
	if index !in 0 .. 32 || ordinal != index.str() || pci.len != 9 || pci[4] != `:` {
		return error('DXGI アダプターの指定が無効です。')
	}
	for i, digit in pci {
		if i != 4 && !(digit >= `0` && digit <= `9`) && !(digit >= `a` && digit <= `f`) {
			return error('DXGI アダプターの指定が無効です。')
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

pub fn ffmpeg_gpu_selection(key string) !FFmpegGPUProbe {
	fields := key.split('/')
	if fields.len != 2 { return error('一覧から GPU アダプターを選んでください。') }
	return ffmpeg_gpu_probe(fields[0], fields[1])
}

fn (gpu FFmpegGPUProbe) choice() string {
	return '${gpu.ordinal}/${gpu.pci}'
}

fn ffmpeg_gpu_choices(pci []u32, flags []u32) []string {
	mut choices := []string{cap: pci.len}
	for ordinal, identity in pci {
		if flags[ordinal] == 0 && pci.filter(it == identity).len == 1 {
			vendor := identity >> 16
			device := identity & 0xffff
			choices << '${ordinal}/${vendor:04x}:${device:04x}'
		}
	}
	return choices
}
