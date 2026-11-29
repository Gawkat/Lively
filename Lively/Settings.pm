package Plugins::Lively::Settings;

use strict;
use base qw(Slim::Web::Settings);

use HTML::Entities qw(encode_entities);

use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(string);

use Plugins::Lively::Helpers;
use Plugins::Lively::Sites;
use Plugins::Lively::Twitch::Token;

my $prefs = preferences('plugin.lively');

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_LIVELY');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/Lively/settings/basic.html');
}

sub prefs {
	return ($prefs, qw(streamlinkPath ffmpegPath lowLatency));
}

sub handler {
	my ($class, $client, $params, $callback, @args) = @_;

	if ($params->{saveSettings}) {
		# unchecked checkboxes aren't submitted at all
		$params->{pref_lowLatency} ||= 0;

		# One entry per line. No comma splitting: URLs may contain commas.
		my (@favourites, @invalid, %seen);
		for my $line (split /[\r\n]+/, $params->{channels} // '') {
			next unless $line =~ /\S/;
			my $uri = Plugins::Lively::Sites->fromInput($line);
			if (!$uri) {
				push @invalid, $line;
			} elsif (!$seen{$uri}++) {
				push @favourites, $uri;
			}
		}
		$prefs->set(favourites => \@favourites);

		if (@invalid) {
			$params->{warning} .= string('PLUGIN_LIVELY_INVALID_CHANNELS') . ' '
				. join(', ', map { encode_entities($_) } @invalid) . '<br/>';
		}

		# The token is never sent back to the browser: the field is always
		# empty, typing a new value replaces it, and a checkbox removes it.
		if ($params->{clearOauthToken}) {
			$prefs->set(oauthToken => '');
		} elsif (defined $params->{oauthToken} && $params->{oauthToken} =~ /\S/) {
			if (my $token = Plugins::Lively::Helpers->normalizeToken($params->{oauthToken})) {
				$prefs->set(oauthToken => $token);
			} else {
				$params->{warning} .= string('PLUGIN_LIVELY_INVALID_TOKEN') . '<br/>';
			}
		}
	}

	# Ask Twitch whether the saved token still works on every visit, since
	# tokens expire or get revoked without the plugin noticing.
	my $token = $prefs->get('oauthToken');
	return $class->SUPER::handler($client, $params) unless $token;

	Plugins::Lively::Twitch::Token->validate($token, sub {
		$params->{oauthStatus} = shift;
		$callback->($client, $params, $class->SUPER::handler($client, $params), @args);
	});

	return;
}

# Runs after prefs are saved and before the page is rendered.
sub beforeRender {
	my ($class, $params) = @_;

	Plugins::Lively::Helpers->refresh() if $params->{saveSettings};

	$params->{channels} = join("\n", map { Plugins::Lively::Sites->toInput($_) } @{ $prefs->get('favourites') || [] });
	$params->{helpers}  = Plugins::Lively::Helpers->status;
	$params->{hasOauthToken} = $prefs->get('oauthToken') ? 1 : 0;
}

1;
