package Plugins::Lively::Twitch::API;

# Anonymous Twitch metadata lookups through the public GQL endpoint (the same
# one the twitch.tv web player uses). No user setup required.

use strict;

use JSON::XS::VersionOneAndTwo;

use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Cache;
use Slim::Utils::Log;

use constant GQL_URL       => 'https://gql.twitch.tv/gql';
use constant GQL_CLIENT_ID => 'kimne78kx3ncx6brgo4mv6wki5h1ko';
use constant CACHE_TTL     => 60;
use constant MAX_BATCH     => 100;

my $log   = logger('plugin.lively');
my $cache = Slim::Utils::Cache->new();

my $QUERY = 'query($l:[String!]){ users(logins:$l){ login displayName profileImageURL(width:300) '
          . 'stream{ title viewersCount game{ name } } } }';

sub normalizeLogin {
	my ($class, $login) = @_;
	$login = lc($login // '');
	$login =~ s{^\s*(?:https?://)?(?:www\.|m\.)?(?:twitch\.tv/)?}{};
	$login =~ s{[/?#].*$}{};
	$login =~ s/\s+$//;
	return $login =~ /^[a-z0-9_]{1,25}$/ ? $login : undef;
}

sub cachedInfo {
	my ($class, $login) = @_;
	return $cache->get("lively_twitch_$login");
}

# getChannels(\@logins, sub { my $infoByLogin = shift; ... })
# Each value is { login, displayName, avatar, live, title, game, viewers },
# or { login, missing => 1 } for channels that don't exist.
# On a network/API error, the callback gets undef.
sub getChannels {
	my ($class, $logins, $cb) = @_;

	my %result;
	my @todo;

	for my $login (@$logins) {
		if (my $info = $class->cachedInfo($login)) {
			$result{$login} = $info;
		} else {
			push @todo, $login;
		}
	}

	return $cb->(\%result) unless @todo;

	my @batch = splice(@todo, 0, MAX_BATCH);

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $http  = shift;
			my $users = eval { from_json($http->content)->{data}->{users} };

			if (ref $users ne 'ARRAY') {
				$log->warn('Unexpected Twitch response: ' . substr($http->content // '', 0, 200));
				return $cb->(undef);
			}

			for my $i (0 .. $#batch) {
				my $login = $batch[$i];
				my $user  = $users->[$i];
				my $info  = $user ? _parseUser($user) : { login => $login, missing => 1, live => 0 };

				$cache->set("lively_twitch_$login", $info, CACHE_TTL);
				$result{$login} = $info;
			}

			# more than MAX_BATCH favourites: fetch the rest, then merge
			if (@todo) {
				return $class->getChannels(\@todo, sub {
					my $rest = shift or return $cb->(undef);
					$cb->({ %result, %$rest });
				});
			}

			$cb->(\%result);
		},
		sub {
			my ($http, $error) = @_;
			$log->warn("Twitch lookup failed: $error");
			$cb->(undef);
		},
		{ timeout => 10 },
	)->post(
		GQL_URL,
		'Client-Id'    => GQL_CLIENT_ID,
		'Content-Type' => 'application/json',
		to_json({ query => $QUERY, variables => { l => \@batch } }),
	);
}

sub getChannel {
	my ($class, $login, $cb) = @_;
	$class->getChannels([$login], sub {
		my $result = shift;
		$cb->($result ? $result->{$login} : undef);
	});
}

sub _parseUser {
	my $user   = shift;
	my $stream = $user->{stream};

	return {
		login       => lc($user->{login}),
		displayName => $user->{displayName},
		avatar      => $user->{profileImageURL},
		live        => $stream ? 1 : 0,
		title       => $stream ? $stream->{title} : undef,
		game        => ($stream && $stream->{game}) ? $stream->{game}->{name} : undef,
		viewers     => $stream ? $stream->{viewersCount} : undef,
	};
}

1;
