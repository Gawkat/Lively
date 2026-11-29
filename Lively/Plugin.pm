package Plugins::Lively::Plugin;

use strict;
use base qw(Slim::Plugin::OPMLBased);

use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(cstring);

use Plugins::Lively::Helpers;
use Plugins::Lively::Playback;
use Plugins::Lively::ProtocolHandler;
use Plugins::Lively::Sites;
use Plugins::Lively::Twitch::Token;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.lively',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_LIVELY',
});

my $prefs = preferences('plugin.lively');

$prefs->init({
	favourites     => [],    # URIs: twitch://x, youtube://@x, kick://x, streamlink://...
	streamlinkPath => '',
	ffmpegPath     => '',
	lowLatency     => 1,
	oauthToken     => '',
	streamlinkArgs => '',    # derived, read by custom-convert.conf
	logDir         => '',    # derived, read by custom-convert.conf
});

sub initPlugin {
	my $class = shift;

	_migratePrefs();

	for my $site (Plugins::Lively::Sites->all) {
		Slim::Player::ProtocolHandlers->registerHandler($site->scheme => 'Plugins::Lively::ProtocolHandler');
	}

	Plugins::Lively::Playback->init();
	Plugins::Lively::Helpers->refresh();
	_checkToken();

	if (main::WEBUI) {
		require Plugins::Lively::Settings;
		Plugins::Lively::Settings->new();
	}

	$class->SUPER::initPlugin(
		feed   => \&handleFeed,
		tag    => 'lively',
		is_app => 1,
		weight => 50,
	);
}

sub getDisplayName { 'PLUGIN_LIVELY' }

# 0.1/0.2 stored Twitch logins in "channels".
sub _migratePrefs {
	my $old = $prefs->get('channels');
	return unless ref $old eq 'ARRAY' && @$old;

	my %have = map { $_ => 1 } @{ $prefs->get('favourites') || [] };
	my @new  = grep { !$have{$_}++ } map { "twitch://$_" } @$old;

	$prefs->set(favourites => [ @{ $prefs->get('favourites') || [] }, @new ]);
	$prefs->remove('channels');
	$log->warn('Moved ' . scalar(@$old) . ' Twitch channels to the new favourites list');
}

# A rejected token otherwise only shows up as failed Twitch playback.
sub _checkToken {
	my $token = $prefs->get('oauthToken') or return;

	Plugins::Lively::Twitch::Token->validate($token, sub {
		my $result = shift;
		if ($result->{state} eq 'invalid') {
			$log->warn('Twitch rejected the saved OAuth token (expired or revoked). Get a new one, or remove it in Lively settings.');
		} elsif ($result->{state} eq 'valid') {
			main::INFOLOG && $log->is_info && $log->info("Twitch OAuth token is valid for $result->{login}");
		}
	});
}

sub favourites {
	return grep { scalar Plugins::Lively::Sites->parseUri($_) } @{ $prefs->get('favourites') || [] };
}

sub addFavourite {
	my ($class, $uri) = @_;
	my @favs = @{ $prefs->get('favourites') || [] };
	return if grep { $_ eq $uri } @favs;
	$prefs->set(favourites => [ @favs, $uri ]);
}

sub handleFeed {
	my ($client, $cb, $args) = @_;

	my @favs  = favourites();
	my @items = (_playByNameItem($client));

	if (!@favs) {
		push @items, { name => cstring($client, 'PLUGIN_LIVELY_NO_CHANNELS'), type => 'text' };
		return $cb->({ items => \@items });
	}

	_lookupAll(\@favs, sub {
		my ($infos, $failed) = @_;

		my (@live, @offline);

		for my $uri (@favs) {
			my $info = $infos->{$uri};
			my $item = _channelItem($client, $uri, $info);

			# Lookup failed: keep the user's order and let them try to play.
			if (!$info || $info->{live}) {
				push @live, $item;
			} else {
				push @offline, $item;
			}
		}

		if ($failed) {
			push @items, { name => cstring($client, 'PLUGIN_LIVELY_LOOKUP_FAILED'), type => 'text' };
		}

		$cb->({ items => [ @items, @live, @offline ] });
	});
}

# Looks up all URIs, one batch per site. cb->({ uri => info|undef }, $anyFailed)
sub _lookupAll {
	my ($uris, $cb) = @_;

	my %bySite;
	for my $uri (@$uris) {
		my ($site, $id) = Plugins::Lively::Sites->parseUri($uri);
		push @{ $bySite{$site} ||= [] }, [ $uri, $id ];
	}

	my %infos;
	my $failed  = 0;
	my $pending = scalar keys %bySite;

	for my $site (keys %bySite) {
		my @pairs = @{ $bySite{$site} };

		$site->getInfos([ map { $_->[1] } @pairs ], sub {
			my $result = shift || {};

			for my $pair (@pairs) {
				my $info = $result->{ $pair->[1] };
				$failed ||= !$info;
				$infos{ $pair->[0] } = $info;
			}

			$cb->(\%infos, $failed) unless --$pending;
		});
	}
}

sub _channelItem {
	my ($client, $uri, $info) = @_;

	my ($site, $id) = Plugins::Lively::Sites->parseUri($uri);
	my $name = ($info && $info->{displayName}) || $id;

	if ($info && $info->{missing}) {
		return {
			name => "$name - " . cstring($client, 'PLUGIN_LIVELY_NO_SUCH_CHANNEL'),
			type => 'text',
		};
	}

	if ($info && !$info->{live}) {
		return {
			name  => "$name (" . $site->name . ') - ' . cstring($client, 'PLUGIN_LIVELY_OFFLINE_SHORT'),
			image => $info->{avatar},
			type  => 'text',
		};
	}

	$info ||= {};
	my @details = ($site->name);
	push @details, $info->{category} if length($info->{category} // '') && $info->{category} ne $site->name;
	push @details, $info->{title}    if length($info->{title} // '');

	return {
		name      => $name,
		line1     => $name,
		line2     => join(' - ', @details),
		image     => $info->{avatar},
		type      => 'audio',
		url       => $uri,
		play      => $uri,
		on_select => 'play',
	};
}

sub _playByNameItem {
	my $client = shift;

	return {
		name => cstring($client, 'PLUGIN_LIVELY_PLAY_BY_NAME'),
		type => 'search',
		url  => sub {
			my ($client, $cb, $args) = @_;

			my $uri = Plugins::Lively::Sites->fromInput($args->{search});
			if (!$uri) {
				# Log exactly what arrived: some clients pass search text
				# through the menu path, where LMS splits it on dots.
				$log->warn(sprintf('Rejected "Play a channel or link" input: "%s"', $args->{search} // '(undef)'));
				return $cb->({ items => [{ name => cstring($client, 'PLUGIN_LIVELY_INVALID_NAME'), type => 'text' }] });
			}

			my ($site, $id) = Plugins::Lively::Sites->parseUri($uri);

			$site->getInfo($id, sub {
				my $info  = shift;
				my $items = [ _channelItem($client, $uri, $info) ];

				# Offer to save it unless it already is a favourite.
				if (!grep { $_ eq $uri } favourites()) {
					push @$items, {
						name        => cstring($client, 'PLUGIN_LIVELY_ADD_FAVOURITE'),
						type        => 'link',
						url         => \&_addFavourite,
						passthrough => [ $uri ],
						nextWindow  => 'parent',
					};
				}

				$cb->({ items => $items });
			});
		},
	};
}

sub _addFavourite {
	my ($client, $cb, $args, $uri) = @_;

	__PACKAGE__->addFavourite($uri);

	$cb->({ items => [{ name => cstring($client, 'PLUGIN_LIVELY_ADDED', Plugins::Lively::Sites->toInput($uri)), type => 'text', showBriefly => 1 }] });
}

1;
