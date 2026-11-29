package Plugins::Lively::ProtocolHandler;

# Handles twitch://, youtube://, kick:// and streamlink:// URIs (see Sites.pm).
# LMS never opens a socket for these: each site's content type routes
# playback to the R-mode rules in custom-convert.conf, which run Streamlink +
# ffmpeg on the https:// URL that getNextTrack sets as the song's streamUrl.

use strict;
use base qw(Slim::Player::Protocols::HTTP);

use Slim::Utils::Log;

use Slim::Utils::Strings qw(cstring);

use Plugins::Lively::Playback;
use Plugins::Lively::Sites;

use constant DEFAULT_ICON => 'plugins/Lively/html/images/icon.png';

my $log = logger('plugin.lively');
my %refreshing;

sub isRemote            { 1 }
sub isAudio             { 1 }
sub canSeek             { 0 }
sub canDirectStream     { 0 }
sub canDirectStreamSong { 0 }
sub getIcon             { DEFAULT_ICON }

sub getFormatForURL {
	my ($class, $url) = @_;
	my ($site) = Plugins::Lively::Sites->parseUri($url);
	return $site ? $site->contentType : undef;
}

sub formatOverride {
	my ($class, $song) = @_;
	return $class->getFormatForURL($song->currentTrack()->url);
}

# Nothing to scan: hand the track straight back so getNextTrack runs.
sub scanUrl {
	my ($class, $url, $args) = @_;
	$args->{cb}->($args->{song}->currentTrack());
}

sub getNextTrack {
	my ($class, $song, $successCb, $errorCb) = @_;

	my $uri = $song->currentTrack()->url;
	my ($site, $id) = Plugins::Lively::Sites->parseUri($uri);

	if (!$site) {
		$log->warn("Refusing to play invalid URI $uri");
		return $errorCb->('PROBLEM_OPENING_REMOTE_URL');
	}

	$site->getInfo($id, sub {
		my $info = shift;

		# undef = lookup failed; try playing anyway and let Streamlink decide.
		if ($info && $info->{missing}) {
			$log->warn("$uri doesn't exist");
			return $errorCb->('PLUGIN_LIVELY_NO_SUCH_CHANNEL');
		}
		if ($info && !$info->{live}) {
			$log->warn("$uri is offline");
			return $errorCb->('PLUGIN_LIVELY_OFFLINE');
		}

		$song->streamUrl($site->streamUrl($id));
		Plugins::Lively::Playback->starting($song->master, $uri);
		main::INFOLOG && $log->is_info && $log->info("Playing $uri via Streamlink");
		$successCb->();
	});
}

sub getMetadataFor {
	my ($class, $client, $url) = @_;

	my ($site, $id) = Plugins::Lively::Sites->parseUri($url);
	return {} unless $site;

	my $info = $site->cachedInfo($id);

	# Cache expired or never fetched: refresh in the background and tell the
	# player to redraw once the new data is in. Clients poll this often, so
	# this also refreshes title/category about once per cache TTL while a
	# stream is playing.
	if (!$info && !$refreshing{$url}++) {
		$site->getInfo($id, sub {
			delete $refreshing{$url};
			Slim::Control::Request::notifyFromArray($client, ['newmetadata']) if $client && $_[0];
		});
	}

	$info ||= {};

	my $title = $info->{title} || $site->webUrl($id);
	if (Plugins::Lively::Playback->isConnecting($client, $url)) {
		$title = cstring($client, 'PLUGIN_LIVELY_CONNECTING') . " $title";
	}
	elsif (my $failure = Plugins::Lively::Playback->failure($client, $url)) {
		$title = cstring($client, 'PLUGIN_LIVELY_COULDNT_PLAY', $failure);
	}

	return {
		artist  => $info->{displayName} || $id,
		title   => $title,
		album   => $info->{category}    || $site->name,
		cover   => $info->{avatar}      || DEFAULT_ICON,
		icon    => DEFAULT_ICON,
		type    => $site->name . ' Live',
		bitrate => '',
	};
}

1;
