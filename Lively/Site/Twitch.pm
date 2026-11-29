package Plugins::Lively::Site::Twitch;

use strict;
use base qw(Plugins::Lively::Site::Base);

use Plugins::Lively::Twitch::API;

sub scheme      { 'twitch' }
sub name        { 'Twitch' }
sub contentType { 'twl' }

sub parseId {
	my ($class, $id) = @_;
	$id = lc($id // '');
	return $id =~ /^[a-z0-9_]{1,25}$/ ? $id : undef;
}

# Accepts twitch.tv links. Bare names are handled by Sites->fromInput,
# which treats them as Twitch for backwards compatibility.
sub parseInput {
	my ($class, $input) = @_;
	return undef unless $input =~ m{^\s*(?:https?://)?(?:www\.|m\.)?twitch\.tv/}i;
	return Plugins::Lively::Twitch::API->normalizeLogin($input);
}

sub streamUrl {
	my ($class, $id) = @_;
	return "https://www.twitch.tv/$id";
}

# Twitch::API already caches, and batches up to 100 logins per request.
sub getInfo {
	my ($class, $id, $cb) = @_;
	Plugins::Lively::Twitch::API->getChannel($id, sub { $cb->(_convert(shift)) });
}

sub cachedInfo {
	my ($class, $id) = @_;
	return _convert(Plugins::Lively::Twitch::API->cachedInfo($id));
}

sub getInfos {
	my ($class, $ids, $cb) = @_;
	Plugins::Lively::Twitch::API->getChannels($ids, sub {
		my $infos = shift;
		$cb->({ map { $_ => ($infos ? _convert($infos->{$_}) : undef) } @$ids });
	});
}

sub _convert {
	my $info = shift or return undef;
	return { %$info, category => $info->{game} };
}

1;
