module playback

fn test_gpu_adapter_proof_requires_matching_single_device_context() {
	gpu := ffmpeg_gpu_probe('0', '8086:46d4')!
	selection := '[AVHWDeviceContext @ 001af0] Selecting d3d11va adapter 0'
	device := '[AVHWDeviceContext @ 001af0] Using device 8086:46d4 (Intel Graphics).'
	assert gpu.adapter_verified(selection + '\n' + device)
	assert !gpu.adapter_verified(device)
	assert !gpu.adapter_verified(selection + '\n' + device.replace('001af0', '002af0'))
	assert !gpu.adapter_verified(selection + '\n' + device.replace('46d4', '46d5'))
	assert !gpu.adapter_verified(selection + '\n' + device + '\n' + device)
}

fn test_gpu_graph_requires_hardware_without_changing_cpu_graph() {
	gpu := ffmpeg_gpu_probe('0', '8086:46d4')!
	cpu := ffmpeg_stream_args([], 'fixture', 0, 0, none)
	hardware := ffmpeg_stream_args([], 'fixture', 0, 0, gpu)
	assert cpu.contains('none')
	assert !cpu.contains('-noauto_conversion_filters')
	assert hardware.contains('d3d11va=decode:0')
	assert hardware.contains('-noauto_conversion_filters')
	assert !hardware.contains('none')
	assert hardware[hardware.index('-vf') + 1].starts_with(ffmpeg_d3d11_readback + ',')
	assert hardware[hardware.index('-af') + 1] == cpu[cpu.index('-af') + 1]
}

fn test_gpu_inventory_requires_explicit_unique_nonsoftware_device() {
	choices := ffmpeg_gpu_choices([u32(0x808646d4), 0x1414008c, 0x1414008c, 0x10020001],
		[u32(0), 0, 1, 1])
	assert choices == ['0/8086:46d4']
	assert ffmpeg_gpu_selection(choices[0])!.choice() == choices[0]
	assert ffmpeg_gpu_selection('2/8086:46d4')!.choice() !in choices
	if _ := ffmpeg_gpu_selection('8086:46d4') { assert false }
	if _ := ffmpeg_gpu_selection('0/8086:46d4/extra') { assert false }
}
