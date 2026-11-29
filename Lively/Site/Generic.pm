package Plugins::Lively::Site::Generic;

# streamlink://<url-escaped URL> for any other site Streamlink supports.
# No live check or metadata: Streamlink finds out when playback starts.
#
# SECURITY: the URL is user input that ends up in a /bin/sh command line,
# inside double quotes where LMS escapes only $ " `. A backslash before a
# quote would let it break out, so only a conservative set of URL
# characters is allowed, and the check runs on every play (parseId), not
# just when the URL is entered.

use strict;
use base qw(Plugins::Lively::Site::Base);

use URI::Escape qw(uri_escape uri_unescape);

sub scheme      { 'streamlink' }
sub name        { 'Streamlink' }
sub contentType { 'sll' }

# Safe characters: RFC 3986 unreserved + reserved, minus ' ( ) * ! which
# have no business in a stream URL and are shell-adjacent.
my $SAFE_URL = qr{^https?://[A-Za-z0-9.-]+(?::\d+)?(?:/[A-Za-z0-9._~:/?#\[\]@&+,;=%-]*)?$};

sub validUrl {
	my ($class, $url) = @_;
	return defined $url && length($url) <= 500 && $url =~ $SAFE_URL ? $url : undef;
}

# Be lenient with what people type (phone keyboards capitalise "Https://",
# some clients URL-encode search input, people leave out the scheme), then
# apply the same strict check as for stored URIs.
sub parseInput {
	my ($class, $input) = @_;
	$input =~ s/^\s+|\s+$//g;

	$input = uri_unescape($input) if $input =~ m{^https?%3A%2F%2F}i;
	$input =~ s{^(https?)://}{lc($1) . '://'}ie;

	# "example.com/x" -> "https://example.com/x" (needs a dotted host)
	if ($input !~ m{^[A-Za-z][A-Za-z0-9+.-]*://} && $input =~ m{^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?:[:/?#]|$)}) {
		$input = "https://$input";
	}

	return $class->validUrl($input);
}

# The id is the plain URL; uri() escapes it so it survives as a single
# opaque part of streamlink://...
sub parseId {
	my ($class, $id) = @_;
	return $class->validUrl(uri_unescape($id // ''));
}

sub uri {
	my ($class, $url) = @_;
	return 'streamlink://' . uri_escape($url);
}

sub streamUrl { $_[1] }

sub fetchInfo {
	my ($class, $url, $cb) = @_;
	my ($host) = $url =~ m{^https?://([^/:?#]+)};
	$host =~ s/^www\.//;
	$cb->({ live => 1, displayName => $host, title => $url, category => 'Streamlink' });
}

1;
