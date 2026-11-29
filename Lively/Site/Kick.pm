package Plugins::Lively::Site::Kick;

# kick://<slug>. Live status from Kick's public channel API (no key needed).

use strict;
use base qw(Plugins::Lively::Site::Base);

use JSON::XS::VersionOneAndTwo;

use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Log;

my $log = logger('plugin.lively');

sub scheme      { 'kick' }
sub name        { 'Kick' }
sub contentType { 'kkl' }

sub parseId {
	my ($class, $id) = @_;
	$id = lc($id // '');
	return $id =~ /^[a-z0-9_-]{1,30}$/ ? $id : undef;
}

sub parseInput {
	my ($class, $input) = @_;
	my ($slug) = $input =~ m{^\s*(?:https?://)?(?:www\.)?kick\.com/([^/?#\s]+)}i or return undef;
	return $class->parseId($slug);
}

sub streamUrl {
	my ($class, $id) = @_;
	return "https://kick.com/$id";
}

sub fetchInfo {
	my ($class, $id, $cb) = @_;

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $data = eval { from_json(shift->content) };

			if (ref $data ne 'HASH') {
				$log->warn("Unexpected Kick response for $id");
				return $cb->(undef);
			}

			my $user   = $data->{user} || {};
			my $stream = $data->{livestream};
			my $live   = ($stream && $stream->{is_live}) ? 1 : 0;
			my ($category) = map { $_->{name} } @{ ($stream && $stream->{categories}) || [] };

			$cb->({
				live        => $live,
				displayName => $user->{username} || $id,
				avatar      => $user->{profile_pic},
				title       => $live ? $stream->{session_title} : undef,
				category    => $live ? $category : undef,
			});
		},
		sub {
			my ($http, $error, $response) = @_;
			if ($response && $response->code == 404) {
				return $cb->({ live => 0, missing => 1 });
			}
			# Kick sits behind Cloudflare, which sometimes blocks server IPs (403).
			$log->warn("Kick lookup failed for $id: $error");
			$cb->(undef);
		},
		{ timeout => 10 },
	)->get(
		"https://kick.com/api/v2/channels/$id",
		'User-Agent' => 'Mozilla/5.0',
		'Accept'     => 'application/json',
	);
}

1;
