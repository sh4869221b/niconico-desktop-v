module localvod

fn test_windows_master_has_one_unambiguous_local_spelling() ! {
	drive, dirs, name := windows_master_path(r'c:\Selected media\movie.master.m3u8')!
	assert drive == 'C:'
	assert dirs == ['Selected media']
	assert name == 'movie.master.m3u8'
	for path in [
		r'D:folder\master.m3u8',
		r'C:/folder/master.m3u8',
		r'\folder\master.m3u8',
		r'\\example.invalid\media\master.m3u8',
		r'\\?\C:\folder\master.m3u8',
		r'\\.\pipe\master.m3u8',
		r'\??\C:\folder\master.m3u8',
		r'C:\folder\..\master.m3u8',
		r'C:\folder.\master.m3u8',
		r'C:\folder \master.m3u8',
		r'C:\folder\\master.m3u8',
		r'C:\folder\base.mp4:master.m3u8',
		r'C:\folder\AUX.m3u8',
		r'C:\COM1\master.m3u8',
		r'C:\LPT9.txt\master.m3u8',
		r'C:\NUL .txt\master.m3u8',
		r'C:\folder\COM¹.m3u8',
		r'C:\folder\short~1.m3u8',
	] {
		if _, _, _ := windows_master_path(path) {
			assert false, path
		}
	}
}

fn test_windows_volume_never_accepts_a_dos_alias_or_redirector() ! {
	assert windows_volume_name(r'\Device\HarddiskVolume4')! == r'\Device\HarddiskVolume4'
	for mapping in [
		r'\??\C:\mounted',
		r'\DosDevices\D:\directory',
		r'\Device\Mup\example.invalid\share',
		r'\Device\LanmanRedirector\Z:\example.invalid\share',
		r'\Device\HarddiskVolume4\subdirectory',
		r'\Device\HarddiskVolume12x',
		r'\Device\HarddiskVolume',
	] {
		if _ := windows_volume_name(mapping) {
			assert false, mapping
		}
	}
}
