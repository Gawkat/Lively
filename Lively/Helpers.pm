package Plugins::Lively::Helpers;

# Finds streamlink and ffmpeg and publishes them to LMS's transcoder under
# plugin-owned names ([lively-streamlink], [lively-ffmpeg] in
# custom-convert.conf), so a custom path here never changes which ffmpeg
# other plugins or LMS's own rules use.
#
# Also publishes the extra Streamlink arguments that the convert rules read
# through the ${plugin.lively.streamlinkArgs}$ placeholder.

use strict;

use File::Spec::Functions qw(catfile);

use Slim::Utils::Log;
use Slim::Utils::Misc;
use Slim::Utils::Prefs;

my $log   = logger('plugin.lively');
my $prefs = preferences('plugin.lively');

# Common install locations that may not be on the LMS service user's PATH.
my %extraPaths = (
	streamlink => [qw(/opt/streamlink/bin/streamlink /usr/local/bin/streamlink /usr/bin/streamlink)],
	ffmpeg     => [qw(/usr/bin/ffmpeg /usr/local/bin/ffmpeg)],
);

my %status;    # name => { path, source } for the settings page

sub status { \%status }

sub refresh {
	my $class = shift;

	for my $name (qw(streamlink ffmpeg)) {
		my ($path, $source) = _resolve($name);
		my $key = "lively-$name";

		if ($path) {
			$Slim::Player::TranscodingHelper::binaries{$key} = $path;
			$log->info("Using $name: $path ($source)");
		} else {
			# no entry => checkBin can't find "lively-$name" => rules are disabled
			delete $Slim::Player::TranscodingHelper::binaries{$key};
			$log->error("Can't find $name. Twitch playback is disabled until it's installed or its path is set in Lively settings.");
		}

		$status{$name} = { path => $path, source => $source };
	}

	$class->refreshArgs();
}

sub refreshArgs {
	my $class = shift;

	my @args;
	push @args, '--twitch-low-latency' if $prefs->get('lowLatency');

	# The OAuth token goes into a private Streamlink config file rather than
	# onto the command line, because LMS logs the full transcoder command.
	if (my $config = $class->_writeStreamlinkConfig()) {
		push @args, qq{--config "$config"};
	}

	$prefs->set(streamlinkArgs => join(' ', @args));

	# the transcoder caches placeholder values in the same hash as binaries
	delete $Slim::Player::TranscodingHelper::binaries{'plugin.lively.streamlinkArgs'};
}

sub normalizeToken {
	my ($class, $token) = @_;
	$token //= '';
	$token =~ s/^\s*(?:OAuth\s+)?//i;
	$token =~ s/\s+$//;
	return $token =~ /^[A-Za-z0-9]{20,64}$/ ? $token : undef;
}

sub streamlinkConfigPath {
	return catfile(Slim::Utils::Prefs::dir(), 'plugin', 'lively-streamlink.conf');
}

# Writes (or removes) the config file. Returns its path when a token is set.
sub _writeStreamlinkConfig {
	my $class = shift;

	my $file  = $class->streamlinkConfigPath();
	my $token = $class->normalizeToken($prefs->get('oauthToken'));

	if (!$token) {
		unlink $file if -e $file;
		return;
	}

	my $dir = catfile(Slim::Utils::Prefs::dir(), 'plugin');
	mkdir $dir unless -d $dir;

	my $old = umask(0077);
	my $ok  = open(my $fh, '>', $file);
	umask($old);

	if (!$ok) {
		$log->error("Can't write $file: $!. Playing without the Twitch OAuth token.");
		return;
	}

	print $fh "# Written by the Lively LMS plugin. Edit the token in the plugin settings instead.\n";
	print $fh "twitch-api-header=Authorization=OAuth $token\n";
	close $fh;
	chmod 0600, $file;

	return $file;
}

sub _resolve {
	my $name = shift;

	if (my $custom = $prefs->get("${name}Path")) {
		return ($custom, 'settings') if -f $custom && -x _;
		$log->warn("Configured $name path '$custom' is not an executable file, falling back to auto-detection");
	}

	if (my $found = Slim::Utils::Misc::findbin($name)) {
		return ($found, 'auto');
	}

	return if main::ISWINDOWS;

	for my $candidate (@{ $extraPaths{$name} }) {
		return ($candidate, 'auto') if -f $candidate && -x _;
	}

	return;
}

1;
