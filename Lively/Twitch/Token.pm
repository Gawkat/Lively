package Plugins::Lively::Twitch::Token;

# Asks Twitch whether an OAuth token is still accepted:
# GET https://id.twitch.tv/oauth2/validate with "Authorization: OAuth <token>"
# returns 200 with the account's login, or 401 once the token has expired or
# been revoked. Used by the settings page and logged at startup, since a bad
# token otherwise only shows up as a playback error.

use strict;

use JSON::XS::VersionOneAndTwo;

use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Log;

use constant VALIDATE_URL => 'https://id.twitch.tv/oauth2/validate';
use constant TIMEOUT      => 5;

my $log = logger('plugin.lively');

# validate($token, sub { my $result = shift; ... }) where $result is
#   { state => 'valid', login => 'name' }
#   { state => 'invalid' }                  Twitch rejected the token
#   { state => 'unknown', error => '...' }  couldn't ask (network, Twitch down)
sub validate {
	my ($class, $token, $cb) = @_;

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $http = shift;
			my $data = eval { from_json($http->content) } || {};

			if (my $login = $data->{login}) {
				return $cb->({ state => 'valid', login => $login });
			}

			# 200 without a login would be an API change; don't call the token bad
			$log->warn('Unexpected Twitch token check response: ' . substr($http->content // '', 0, 200));
			$cb->({ state => 'unknown', error => 'unexpected response' });
		},
		sub {
			my ($http, $error, $response) = @_;
			my $code = $response ? $response->code : 0;

			return $cb->({ state => 'invalid' }) if $code == 401;

			$log->warn("Couldn't check the Twitch OAuth token: $error");
			$cb->({ state => 'unknown', error => $error });
		},
		{ timeout => TIMEOUT },
	)->get(VALIDATE_URL, 'Authorization' => "OAuth $token");
}

1;
