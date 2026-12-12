module niconico

fn test_comment_keys_never_promote_anonymous_numeric_ids() {
	assert comment_user_key('12345', []) == '12345'
	assert comment_user_key('12345', ['red', '184']) == ''
	assert comment_user_key('opaque-1', ['184']) == 'opaque-1'
	assert comment_user_key('a'.repeat(65), []) == ''
	assert comment_user_key('a/b', []) == ''
}
