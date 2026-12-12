module librarymodel

import os

fn test_comment_rule_scopes_and_atomic_updates() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	one := open_store(dir)!
	two := open_store(dir)!
	assert one.comment_rules()!.len == 0
	public_key := comment_rule('sm100', '12345')!
	assert public_key == comment_rule('sm200', '12345')!
	anon := comment_rule('sm100', 'nvc:synthetic-opaque')!
	assert anon != comment_rule('sm200', 'nvc:synthetic-opaque')!
	assert one.change_comment_rule(public_key, true)! == [public_key]
	assert two.change_comment_rule(anon, true)! == [public_key, anon]
	assert one.change_comment_rule(public_key, false)! == [anon]
	assert two.comment_rules()! == [anon]
	assert !os.read_file(os.join_path(dir, ng_file))!.contains('synthetic-opaque')
	assert two.change_comment_rule(anon, false)!.len == 0
	assert one.comment_rules()!.len == 0
	assert !os.exists(os.join_path(dir, file_name))
	os.write_file(os.join_path(dir, ng_file), 'broken')!
	if _ := one.change_comment_rule(public_key, true) {
		assert false
	}
	assert os.read_file(os.join_path(dir, ng_file))! == 'broken'
}
