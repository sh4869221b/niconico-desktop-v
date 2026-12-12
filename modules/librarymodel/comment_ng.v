module librarymodel

import crypto.sha256
import danmaku
import niconico

const ng_file = 'comment-ng-v1.txt'
const ng_header = 'NiconicoDesktopV NG 1\n'

pub fn is_public_comment_id(user string) bool {
	return user.len > 0 && user.len <= 20 && user[0] != `0` && user.bytes().all(it.is_digit())
}

// Only canonical decimal public IDs apply across videos. The video ID
// participates in the digest so anonymous identities cannot be linked by it.
pub fn comment_rule(video string, user string) !string {
	if user.len == 0 || user.len > 64 {
		return LibraryError{ kind: .invalid_input }
	}
	public_id := is_public_comment_id(user)
	scope := if public_id { '*' } else { video }
	if !public_id && !ng_video(scope) {
		return LibraryError{ kind: .invalid_input }
	}
	return scope + '/' + sha256.hexhash(scope + '/' + user)
}

fn ng_video(video string) bool {
	target := niconico.parse_resource(video) or { return false }
	return target.kind == .video && target.id == video
}

fn valid_rule(rule string) bool {
	scope, digest := rule.split_once('/') or { return false }
	return (scope == '*' || ng_video(scope)) && digest.len == 64
		&& digest.bytes().all(it.is_digit() || (it >= `a` && it <= `f`))
}

fn (store Store) read_rules() ![]string {
	data := store.read_bounded(ng_file, ng_header)!
	if !data.starts_with(ng_header) || !data.ends_with('\n') {
		return LibraryError{ kind: .corrupt }
	}
	mut rules := []string{}
	mut seen := map[string]bool{}
	for rule in data[ng_header.len..].split_into_lines() {
		if rules.len >= danmaku.max_blocked_users || !valid_rule(rule) || rule in seen {
			return LibraryError{ kind: .corrupt }
		}
		seen[rule] = true
		rules << rule
	}
	return rules
}

pub fn (store Store) comment_rules() ![]string {
	guard := store.acquire_lock()!
	defer { guard.release() }
	return store.read_rules()
}

pub fn (store Store) change_comment_rule(rule string, blocked bool) ![]string {
	if !valid_rule(rule) { return LibraryError{ kind: .invalid_input } }
	guard := store.acquire_lock()!
	defer { guard.release() }
	mut rules := store.read_rules()!
	index := rules.index(rule)
	if blocked == (index >= 0) { return rules }
	if blocked {
		if rules.len >= danmaku.max_blocked_users { return LibraryError{ kind: .limit_exceeded } }
		rules << rule
	} else {
		rules.delete(index)
	}
	store.publish_data(ng_file, ng_header + if rules.len > 0 { rules.join('\n') + '\n' } else { '' })!
	return rules
}
