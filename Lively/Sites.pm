package Plugins::Lively::Sites;

# Registry of supported sites. Order matters for fromInput: specific sites
# first, the generic Streamlink fallback last.

use strict;

use Plugins::Lively::Site::Twitch;
use Plugins::Lively::Site::YouTube;
use Plugins::Lively::Site::Kick;
use Plugins::Lively::Site::Generic;

my @SITES = qw(
	Plugins::Lively::Site::Twitch
	Plugins::Lively::Site::YouTube
	Plugins::Lively::Site::Kick
	Plugins::Lively::Site::Generic
);

my %BY_SCHEME = map { $_->scheme => $_ } @SITES;

sub all { @SITES }

sub forScheme { $BY_SCHEME{ $_[1] } }

# (class, uri) -> (site class, id), or () if the URI is unknown or invalid.
sub parseUri {
	my ($class, $uri) = @_;
	my ($scheme) = ($uri // '') =~ m{^([a-z]+)://} or return;
	my $site = $BY_SCHEME{$scheme} or return;
	my $id   = $site->idFromUri($uri);
	return defined $id ? ($site, $id) : ();
}

# Turns what a user typed (bare Twitch name, @youtube handle, or any link)
# into a URI, or undef if it can't be played.
sub fromInput {
	my ($class, $input) = @_;
	return undef unless defined $input && $input =~ /\S/;

	$input =~ s/^\s+|\s+$//g;

	# LMS's classic web UI replaces every "." in search text with a space
	# (Slim/Web/XMLBrowser.pm, bug 17373), so "twitch.tv/pgl" arrives as
	# "twitch tv/pgl". Links and @handles never contain spaces, so in input
	# that looks like one, spaces can only be former dots. The result still
	# goes through each site's strict validation.
	if ($input =~ m{[/@]} && $input !~ /\s{2,}/) {
		$input =~ s/ /./g;
	}

	# a bare word is a Twitch channel, as in earlier versions
	if ($input =~ /^\s*[A-Za-z0-9_]{1,25}\s*$/) {
		my $site = $BY_SCHEME{twitch};
		return $site->uri($site->parseId($input =~ s/\s+//gr));
	}

	# existing URIs (e.g. pasted from the favourites list)
	if (my ($site, $id) = $class->parseUri($input =~ s/^\s+|\s+$//gr)) {
		return $site->uri($id);
	}

	for my $site (@SITES) {
		my $id = $site->parseInput($input);
		return $site->uri($id) if defined $id;
	}

	return undef;
}

# Display form for the settings textarea: the site's web URL.
sub toInput {
	my ($class, $uri) = @_;
	my ($site, $id) = $class->parseUri($uri) or return $uri;
	return $site->webUrl($id);
}

1;
