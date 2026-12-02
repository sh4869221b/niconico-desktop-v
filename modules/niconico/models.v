module niconico

pub enum ErrorKind {
	invalid_input
	unsupported_sort
	snapshot_miss
	transport
	timeout
	invalid_response
	access_denied
	unavailable
	rate_limited
	service
}

pub struct ServiceError {
	Error
pub:
	kind   ErrorKind
	status int
}

pub fn (e ServiceError) msg() string {
	return match e.kind {
		.invalid_input { 'Invalid Niconico request' }
		.unsupported_sort { 'This sorting mode is unavailable in Snapshot Search' }
		.snapshot_miss { 'No video with this ID in the Snapshot Search index' }
		.transport { 'Could not connect to Niconico' }
		.timeout { 'Niconico request timed out' }
		.invalid_response { 'Unexpected Niconico response' }
		.access_denied { 'Access to this Niconico resource was denied' }
		.unavailable { 'This Niconico resource is unavailable' }
		.rate_limited { 'Niconico is limiting requests' }
		.service { 'Niconico request failed' }
	}
}

pub fn (e ServiceError) code() int {
	return e.status
}

pub enum PublisherKind {
	user
	channel
}

pub struct Publisher {
pub:
	kind PublisherKind
	id   string
	name string
}

// SnapshotFieldState describes a requested string field from Snapshot Search.
pub enum SnapshotFieldState {
	unavailable // omitted or null
	empty
	present
	rejected // supplied URL failed the thumbnail policy
}

pub struct SnapshotFieldStates {
pub:
	posted_at       SnapshotFieldState
	last_comment_at SnapshotFieldState
	thumbnail_url   SnapshotFieldState
}

pub struct Video {
pub:
	id               string
	title            string
	description      string
	thumbnail_url    string
	posted_at        string
	last_comment_at  string
	duration_seconds ?i64
	views            ?i64
	comments         ?i64
	likes            ?i64
	mylists          ?i64
	tags             ?[]string
	publisher        ?Publisher
	thumbnail_masked bool
	snapshot_fields  ?SnapshotFieldStates
}

// VideoSlot preserves the position of an unavailable video in a collection.
pub struct VideoSlot {
pub:
	video ?Video
}

pub struct PageRequest {
pub:
	page int = 1
	size int = 32
}

pub struct Page[T] {
pub:
	items    []T
	total    ?i64
	has_next bool
}

pub struct PublisherVideos {
pub:
	publisher Publisher
	videos    Page[VideoSlot]
}

pub struct Mylist {
pub:
	id            string
	name          string
	description   string
	item_count    ?i64
	publisher     ?Publisher
	thumbnail_url string
}

pub struct MylistDetail {
pub:
	mylist Mylist
	videos Page[VideoSlot]
}

pub struct Series {
pub:
	id            string
	title         string
	description   string
	publisher     ?Publisher
	thumbnail_url string
}

pub struct SeriesDetail {
pub:
	series Series
	videos Page[VideoSlot]
}
