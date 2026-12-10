// This module is built only by an isolated verification command.
module niconico

import net.http
import net.urllib
import x.json2

struct GuestObservationMeta {
	status int
	error_code string @[json: 'errorCode']
	message string
}

struct GuestObservationRestriction {
	reason_code string @[json: 'reasonCode']
}

struct GuestObservationEnvelope {
	meta GuestObservationMeta
	data GuestObservationRestriction
}

fn guest_error_class(result GuestObservationEnvelope) string {
	reason := match result.data.reason_code {
		'HARMFUL_VIDEO' { 'sensitive_video_guest_restricted' }
		'DOMESTIC_VIDEO', 'HIGH_RISK_COUNTRY_VIDEO' { 'regional_restriction' }
		'CHANNEL_MEMBER_ONLY' { 'channel_membership_required' }
		'PPV_VIDEO' { 'pay_per_view_required' }
		'PREMIUM_ONLY' { 'premium_membership_required' }
		'HIDDEN_VIDEO' { 'video_not_publicly_watchable' }
		else { '' }
	}
	if reason != '' {
		return reason
	}
	meta := result.meta
	text := (meta.error_code + ' ' + meta.message).to_lower()
	if text.contains('login') || text.contains('sign in') || text.contains('ログイン')
		|| text.contains('unauthenticated') || text.contains('authentication') {
		return 'login_or_authentication'
	}
	if text.contains('entitle') || text.contains('payment') || text.contains('premium')
		|| text.contains('権限') || text.contains('forbidden') || text.contains('not_allowed') {
		return 'entitlement_or_policy'
	}
	if text.contains('not_found') || text.contains('not found') || text.contains('削除') {
		return 'video_or_resource_missing'
	}
	if text.contains('invalid_request') || text.contains('invalid_parameter')
		|| text.contains('bad_request') || text.contains('invalid argument') {
		return 'invalid_request'
	}
	if text.trim_space() == '' {
		return 'none'
	}
	return 'unclassified_provider_error'
}

pub fn observe_guest_watch(id string) {
	if id !in ['sm46957488', 'sm9'] {
		return
	}
	c := WatchClient{
		fetch: fn [id] (conf http.FetchConfig) !http.Response {
			url := urllib.parse(conf.url)!
			if url.scheme != 'https' || (url.host != 'www.nicovideo.jp' && url.host != 'nvapi.nicovideo.jp') {
				return error('not a first-party guest endpoint')
			}
			stage := if conf.method == .get { 'watch_metadata' } else { 'hls_permission' }
			res := fetch_watch_response(conf) or {
				println('${id} ${stage}: direct_https_transport_failed')
				return err
			}
			if envelope := json2.decode[GuestObservationEnvelope](res.body) {
				println('${id} ${stage}: HTTP ${res.status_code}, envelope HTTP ${envelope.meta.status}, ${guest_error_class(envelope)}')
			} else {
				println('${id} ${stage}: HTTP ${res.status_code}, no recognized response envelope')
			}
			return res
		}
	}
	_ = c.authorize(id, '', .auto) or {
		if err is WatchError {
			println('${id} result: ${err.reason}, HTTP ${err.status}')
		} else {
			println('${id} result: unclassified_error')
		}
		return
	}
	println('${id} result: guest_grant_accepted')
}
