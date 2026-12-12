module danmaku

pub const max_input_bytes = 2 * 1024 * 1024
pub const max_comments = 10_000
pub const max_position_ms = i64(24 * 60 * 60 * 1000)
pub const max_blocked_users = 2048

const max_text_bytes = 512
const max_text_lines = 8
const max_user_key_bytes = 64
const max_commands = 16
const max_command_bytes = 24

pub const scrolling_lanes = 12
pub const top_lanes = 4
pub const bottom_lanes = 4
pub const max_active_comments = scrolling_lanes + top_lanes + bottom_lanes
pub const scrolling_duration_ms = i64(4000)
pub const fixed_duration_ms = i64(3000)

pub enum Placement {
	scrolling
	top
	bottom
}

pub enum Size {
	medium
	small
	big
}

pub struct Style {
pub:
	placement Placement
	size      Size
	rgb       u32 = 0xffffff
}

pub struct Comment {
pub:
	position_ms i64
	user_key    string
	text        string
	style       Style
}

// Timeline owns a sorted, immutable batch.
pub struct Timeline {
	rows []Comment
}

pub fn (timeline &Timeline) len() int {
	return timeline.rows.len
}

// same_rows compares the normalized comments in display order.
pub fn (timeline &Timeline) same_rows(other Timeline) bool {
	return timeline.rows == other.rows
}

pub fn (timeline &Timeline) copy_rows() []Comment {
	return timeline.rows.clone()
}

// A local player process receives normalized comments, including their styles.
pub fn timeline_from_player_rows(rows []Comment) !Timeline {
	if rows.len > max_comments { return ModelError{kind: .limit_exceeded} }
	mut previous := i64(0)
	for row in rows {
		if row.position_ms < previous || row.position_ms > max_position_ms
			|| row.text.len == 0 || row.text.len > max_text_bytes || row.user_key.len > max_user_key_bytes
			|| row.style.placement !in [.scrolling, .top, .bottom]
			|| row.style.size !in [.medium, .small, .big] || row.style.rgb > 0xffffff {
			return ModelError{kind: .invalid_input}
		}
		previous = row.position_ms
	}
	return Timeline{rows: rows.clone()}
}

// CommentSource returns a normalized batch from an authorized source.
pub interface CommentSource {
	load(video_key string) !Timeline
}

pub enum ErrorKind {
	invalid_input
	limit_exceeded
	invalid_cursor
}

pub struct ModelError {
	Error
pub:
	kind ErrorKind
}

pub fn (e ModelError) msg() string {
	return match e.kind {
		.invalid_input { 'Invalid comment data' }
		.limit_exceeded { 'Comment model limit exceeded' }
		.invalid_cursor { 'Comment list position is unavailable' }
	}
}
