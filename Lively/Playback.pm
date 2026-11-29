package Plugins::Lively::Playback;

# Tracks stream start-up per player, to
#  - show "Connecting..." in now-playing until audio actually starts
#    (LMS sends "playlist newsong" when it does), and
#  - explain failures: Streamlink's stderr goes to a per-player log file
#    (see custom-convert.conf). If playback stops or moves on before audio
#    started, the last error from that file is shown on the player.
#
# When Streamlink fails outright, LMS normally notices the empty stream and
# sends "stop" (seen on the LXC). As a safety net in case it doesn't, while
# a start is pending a watchdog polls the log for a fatal error (Streamlink's
# CLI prints those as "error: ..." at the start of a line, unlike
# recoverable "[stream.hls][error] ..." messages) and gives up after
# START_TIMEOUT seconds. Either way it stops playback and shows why.

use strict;

use File::Spec::Functions qw(catdir catfile);

use Slim::Control::Request;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(cstring);
use Slim::Utils::Timers;

use constant MESSAGE_SECONDS => 8;
use constant POLL_SECONDS    => 2;
use constant START_TIMEOUT   => 45;

my $log   = logger('plugin.lively');
my $prefs = preferences('plugin.lively');

my %attempts;    # master client id => { uri, started }
my %failures;    # master client id => { uri, message } of the last failed start

sub init {
	my $class = shift;

	my $dir = catdir(preferences('server')->get('cachedir'), 'lively');
	mkdir $dir unless -d $dir;

	# The directory is pasted into a /bin/sh command between double quotes.
	if ($dir =~ /["\$`\\]/ || !-w $dir) {
		$log->warn("Can't use $dir for Streamlink error logs; error details won't be shown on players");
		$dir = main::ISWINDOWS ? ($ENV{TEMP} || 'C:/Windows/Temp') : '/tmp';
	}

	$prefs->set(logDir => $dir);
	delete $Slim::Player::TranscodingHelper::binaries{'plugin.lively.logDir'};

	Slim::Control::Request::subscribe(\&_onPlaylistEvent, [['playlist'], ['newsong', 'stop']]);
}

sub logFile {
	my ($class, $client) = @_;
	# same transformation LMS applies for $CLIENTID$
	(my $id = $client->id) =~ tr/.:/-/;
	return catfile($prefs->get('logDir'), "streamlink-$id.log");
}

# Called from getNextTrack just before LMS starts the convert pipeline.
sub starting {
	my ($class, $client, $uri) = @_;
	return unless $client;
	$client = $client->master;

	unlink $class->logFile($client);
	delete $failures{ $client->id };
	$attempts{ $client->id } = { uri => $uri, started => time() };
	Slim::Control::Request::notifyFromArray($client, ['newmetadata']);

	Slim::Utils::Timers::killTimers($client, \&_watchdog);
	Slim::Utils::Timers::setTimer($client, time() + POLL_SECONDS, \&_watchdog);
}

sub isConnecting {
	my ($class, $client, $uri) = @_;
	return 0 unless $client;
	my $attempt = $attempts{ $client->master->id } or return 0;
	return $attempt->{uri} eq $uri;
}

sub _watchdog {
	my $client  = shift;
	my $attempt = $attempts{ $client->id } or return;

	if (my $fatal = _lastError(__PACKAGE__->logFile($client), qr/^error:/i)) {
		return _giveUp($client, $attempt, _friendly($client, $fatal), "Streamlink failed: $fatal");
	}

	if (time() - $attempt->{started} >= START_TIMEOUT) {
		return _giveUp($client, $attempt, cstring($client, 'PLUGIN_LIVELY_ERR_TIMEOUT'),
			'no audio after ' . START_TIMEOUT . ' s');
	}

	Slim::Utils::Timers::setTimer($client, time() + POLL_SECONDS, \&_watchdog);
}

sub _giveUp {
	my ($client, $attempt, $message, $logText) = @_;

	$log->warn("$attempt->{uri}: $logText");
	_fail($client, $attempt, $message);

	# clear before stopping, so the "stop" event isn't reported a second time
	_clear($client);

	# Nothing will ever play (or LMS hasn't noticed yet): make sure it stops.
	$client->execute(['stop']);
}

# Every way out of "connecting" must tell clients to re-read now-playing,
# or they keep showing the "Connecting..." title they last fetched.
sub _clear {
	my $client = shift;
	delete $attempts{ $client->id };
	Slim::Utils::Timers::killTimers($client, \&_watchdog);
	Slim::Control::Request::notifyFromArray($client, ['newmetadata']);
}

sub _onPlaylistEvent {
	my $request = shift;
	my $client  = $request->client or return;
	$client     = $client->master;

	my $attempt = $attempts{ $client->id } or return;

	if ($request->isCommand([['playlist'], ['newsong']])) {
		my $song = $client->playingSong;
		my $url  = $song ? $song->currentTrack->url : '';

		if ($url eq $attempt->{uri}) {
			_clear($client);
			main::INFOLOG && $log->is_info && $log->info(sprintf('%s started after %d s', $url, time() - $attempt->{started}));
			return;
		}
	}

	# Stopped, or moved on to another track, before any audio played.
	# No error line means the user stopped it themselves.
	if (my $error = _lastError(__PACKAGE__->logFile($client))) {
		$log->warn("Streamlink failed for $attempt->{uri}: $error");
		_fail($client, $attempt, _friendly($client, $error));
	}

	_clear($client);
}

# Remember the failure so now-playing can show it (every client displays
# now-playing; not every client shows showBriefly popups), and try a popup.
sub _fail {
	my ($client, $attempt, $message) = @_;
	$failures{ $client->id } = { uri => $attempt->{uri}, message => $message };
	_showError($client, $message);
}

# The reason the last start of $uri failed on this player, if it did.
sub failure {
	my ($class, $client, $uri) = @_;
	return undef unless $client;
	my $failure = $failures{ $client->master->id } or return undef;
	return $failure->{uri} eq $uri ? $failure->{message} : undef;
}

sub _showError {
	my ($client, $message) = @_;
	my $title = cstring($client, 'PLUGIN_LIVELY_STREAM_FAILED');

	for my $player ($client->syncGroupActiveMembers) {
		$player->showBriefly({
			line => [ $title, $message ],
			jive => {
				type     => 'popupplay',
				text     => [ $title, $message ],
				duration => MESSAGE_SECONDS * 1000,
			},
		}, {
			scroll    => 1,
			firstline => 1,
			block     => 1,
			duration  => MESSAGE_SECONDS,
		});
	}
}

sub _lastError {
	my ($file, $pattern) = @_;
	$pattern ||= qr/\berror\b/i;

	open(my $fh, '<', $file) or return;
	my $last;
	while (my $line = <$fh>) {
		$line =~ s/\s+$//;
		$last = $line if $line =~ $pattern;
	}
	close $fh;
	return $last;
}

my @KNOWN = (
	[ qr/No playable streams found/i                   => 'PLUGIN_LIVELY_ERR_NO_STREAMS' ],
	[ qr/Unauthorized|token is invalid/i               => 'PLUGIN_LIVELY_ERR_AUTH' ],
	[ qr/\b403\b|Forbidden|geo|not available in your/i => 'PLUGIN_LIVELY_ERR_BLOCKED' ],
	[ qr/No plugin can handle/i                        => 'PLUGIN_LIVELY_ERR_UNSUPPORTED' ],
	[ qr/timed? ?out|Connection|resolve/i              => 'PLUGIN_LIVELY_ERR_NETWORK' ],
);

sub _friendly {
	my ($client, $error) = @_;

	for my $known (@KNOWN) {
		return cstring($client, $known->[1]) if $error =~ $known->[0];
	}

	$error =~ s/^\s*(?:\[[^\]]*\]\s*)*(?:error:\s*)?//i;
	return 'Streamlink: ' . (length($error) > 120 ? substr($error, 0, 117) . '...' : $error);
}

1;
