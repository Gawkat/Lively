package Plugins::Lively::Site::YouTube;

# youtube://@handle or youtube://UC<channel id>. Plays the channel's current
# livestream via https://www.youtube.com/<channel>/live.
#
# There is no key-free API, so live status comes from the /live page:
#   live    -> canonical link is /watch?v=..., and "isLiveNow":true
#   offline -> canonical link is the channel page (or an upcoming stream)
#   missing -> HTTP 404

use strict;
use base qw(Plugins::Lively::Site::Base);

use Encode qw(decode_utf8);
use HTML::Entities qw(decode_entities);

use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Log;

my $log = logger('plugin.lively');

sub scheme      { 'youtube' }
sub name        { 'YouTube' }
sub contentType { 'ytl' }

# The /live page is 1-2 MB, so cache a bit longer than the API-based sites.
sub cacheTtl    { 120 }

sub parseId {
	my ($class, $id) = @_;
	$id //= '';
	return $id if $id =~ /^\@[A-Za-z0-9._-]{3,30}$/;
	return $id if $id =~ /^UC[A-Za-z0-9_-]{22}$/;
	return undef;
}

sub parseInput {
	my ($class, $input) = @_;
	$input =~ s/^\s+|\s+$//g;

	return $class->parseId($input) if $input =~ /^\@/;

	my ($path) = $input =~ m{^(?:https?://)?(?:www\.|m\.)?youtube\.com/([^?#]+)}i or return undef;
	return $class->parseId($1) if $path =~ m{^(\@[^/]+)};
	return $class->parseId($1) if $path =~ m{^channel/([^/]+)};
	return undef;
}

sub streamUrl {
	my ($class, $id) = @_;
	my $path = $id =~ /^\@/ ? $id : "channel/$id";
	return "https://www.youtube.com/$path/live";
}

sub webUrl {
	my ($class, $id) = @_;
	return $id =~ /^\@/ ? "https://www.youtube.com/$id" : "https://www.youtube.com/channel/$id";
}

sub fetchInfo {
	my ($class, $id, $cb) = @_;

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $html = decode_utf8(shift->content // '');

			my ($canonical) = $html =~ m{<link rel="canonical" href="([^"]+)"};
			my ($ogTitle)   = $html =~ m{<meta property="og:title" content="([^"]*)"};
			my ($ogImage)   = $html =~ m{<meta property="og:image" content="([^"]*)"};
			my ($owner)     = $html =~ m{"ownerChannelName":"((?:[^"\\]|\\.)*)"};

			if (!$canonical) {
				$log->warn("Unexpected YouTube page for $id");
				return $cb->(undef);
			}

			my $live = ($canonical =~ m{/watch\?v=} && $html =~ /"isLiveNow":true/) ? 1 : 0;

			$cb->({
				live        => $live,
				displayName => $live ? _unescapeJson($owner // $id) : decode_entities($ogTitle // $id),
				title       => $live ? decode_entities($ogTitle // '') : undef,
				avatar      => $ogImage ? decode_entities($ogImage) : undef,
				category    => 'YouTube',
			});
		},
		sub {
			my ($http, $error, $response) = @_;
			if ($response && $response->code == 404) {
				return $cb->({ live => 0, missing => 1 });
			}
			$log->warn("YouTube lookup failed for $id: $error");
			$cb->(undef);
		},
		{ timeout => 15 },
	)->get(
		$class->streamUrl($id),
		'User-Agent'      => 'Mozilla/5.0',
		'Accept-Language' => 'en',
		# skips the EU cookie-consent interstitial
		'Cookie'          => 'SOCS=CAI',
	);
}

sub _unescapeJson {
	my $s = shift;
	$s =~ s/\\u([0-9a-fA-F]{4})/chr(hex($1))/ge;
	$s =~ s/\\(.)/$1/g;
	return $s;
}

1;
