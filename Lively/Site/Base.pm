package Plugins::Lively::Site::Base;

# Base class for a livestream site. A site maps its own URI scheme
# (e.g. kick://<slug>) to a Streamlink URL and an LMS content type, and
# knows how to look up whether a channel is live.
#
# Info hashes returned by getInfo/getInfos all have this shape:
#   { live => 0|1, missing => 0|1, displayName, avatar, title, category }
# getInfo passes undef when the lookup itself failed (network, API change).
#
# SECURITY: the stream URL ends up inside a /bin/sh command line (LMS quotes
# it with "..." and escapes only $ " `). Every id a site accepts must be
# validated with a strict pattern in parseId, and streamUrl must only be
# built from validated ids.

use strict;

use Slim::Utils::Cache;

use constant CACHE_TTL => 60;

my $cache = Slim::Utils::Cache->new();

# --- to be provided by subclasses -------------------------------------------

sub scheme      { die 'abstract' }    # 'kick'
sub name        { die 'abstract' }    # 'Kick'
sub contentType { die 'abstract' }    # 'kkl', must match custom-types.conf

# Returns the canonical id for user input (name, link, ...), or undef.
sub parseInput  { undef }

# Returns the id if it's valid for a URI of this scheme, or undef.
sub parseId     { undef }

sub streamUrl   { die 'abstract' }    # (class, id) -> https://...
sub webUrl      { $_[0]->streamUrl($_[1]) }

# (class, id, cb) -> cb->(info or undef)
sub fetchInfo   { $_[3]->({ live => 1, displayName => $_[1] }) }

sub cacheTtl    { CACHE_TTL }

# --- shared ------------------------------------------------------------------

sub uri {
	my ($class, $id) = @_;
	return $class->scheme . '://' . $id;
}

sub idFromUri {
	my ($class, $uri) = @_;
	my $scheme = $class->scheme;
	my ($id) = ($uri // '') =~ m{^\Q$scheme\E://(.+)$};
	return defined $id ? $class->parseId($id) : undef;
}

sub cachedInfo {
	my ($class, $id) = @_;
	return $cache->get('lively_' . $class->scheme . "_$id");
}

sub getInfo {
	my ($class, $id, $cb) = @_;

	if (my $cached = $class->cachedInfo($id)) {
		return $cb->($cached);
	}

	$class->fetchInfo($id, sub {
		my $info = shift;
		$cache->set('lively_' . $class->scheme . "_$id", $info, $class->cacheTtl) if $info;
		$cb->($info);
	});
}

# (class, \@ids, cb) -> cb->({ id => info|undef }). Override to batch.
sub getInfos {
	my ($class, $ids, $cb) = @_;

	my %result;
	my $pending = scalar @$ids or return $cb->({});

	for my $id (@$ids) {
		$class->getInfo($id, sub {
			$result{$id} = shift;
			$cb->(\%result) unless --$pending;
		});
	}
}

1;
