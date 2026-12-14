package EFI::Exception;

use strict;
use warnings;
use Carp qw(longmess);
use Scalar::Util qw(blessed);
use Exporter qw(import);
use overload '""' => \&as_string, fallback => 1;

use EFI::ExitCodes qw(
    EX_OK
    EX_GENERAL
    EX_NOINPUT
    EX_UNAVAILABLE
    EX_IOERR
    EX_TEMPFAIL
    EX_NOPERM
    EX_CONFIG
    %CODE_NAMES
    exit_code_name
    is_valid_exit_code
);

our @EXPORT_OK = qw(run_cli install_die_handler format_error);

sub new {
    my ($class, %args) = @_;
    my $code = $args{code};
    $code = EX_GENERAL unless is_valid_exit_code($code);

    my $message = $args{message} // $args{user_message} // 'Unexpected error';
    chomp $message;
    my $user_message = $args{user_message} // $message;
    chomp $user_message;

    return bless {
        code         => int($code),
        message      => $message,
        user_message => $user_message,
        details      => $args{details} // {},
        trace        => longmess($message),
    }, $class;
}

sub throw {
    my ($class, %args) = @_;
    die $class->new(%args);
}

sub code         { return $_[0]->{code}; }
sub message      { return $_[0]->{message}; }
sub user_message { return $_[0]->{user_message}; }
sub details      { return $_[0]->{details}; }
sub trace        { return $_[0]->{trace}; }
sub code_name    { return exit_code_name($_[0]->{code}); }

sub format_error {
    my ($code, $msg) = @_;
    $code = EX_GENERAL unless is_valid_exit_code($code);
    my $name = exit_code_name($code);
    $msg = 'Unexpected error' unless defined $msg && length($msg);
    chomp $msg;
    return sprintf("[EFI_ERROR code=%d name=%s] %s\n", int($code), $name, $msg);
}

sub as_string {
    my ($self) = @_;
    return format_error($self->{code}, $self->{user_message});
}

sub classify_error {
    my ($err) = @_;
    return (EX_GENERAL, 'Unexpected error') unless defined $err;

    if (blessed($err) && $err->isa('EFI::Exception')) {
        return ($err->code(), $err->user_message());
    }

    my $text = "$err";
    chomp $text;

    my $code = EX_GENERAL;
    if ($text =~ /Access denied|Permission denied/i) {
        $code = EX_NOPERM;
    } elsif ($text =~ /Can't connect|Lost connection|server has gone away|database is locked|SQLITE_BUSY|Connection refused|timed out/i) {
        $code = EX_TEMPFAIL;
    } elsif ($text =~ /No such file or directory/i) {
        $code = EX_NOINPUT;
    } elsif ($text =~ /No space left on device|Input\/output error|Broken pipe/i) {
        $code = EX_IOERR;
    } elsif ($text =~ /Unknown database|Unknown MySQL server|Can't locate .* in \@INC/i) {
        $code = EX_CONFIG;
    }

    return ($code, $text);
}

sub handle_error {
    my ($err) = @_;
    if (blessed($err) && $err->isa('EFI::Exception')) {
        print STDERR $err->as_string();
        print STDERR $err->trace() if $ENV{EFI_DEBUG};
        return $err->code();
    }

    my ($code, $text) = classify_error($err);
    print STDERR format_error($code, $text);
    return $code;
}

# Install a safe $SIG{__DIE__} handler guarded by $^S so eval {} blocks and
# compilation-time failures are never intercepted, while uncaught runtime
# exceptions emit standardized [EFI_ERROR ...] lines and exit strictly < 124.
sub install_die_handler {
    $SIG{__DIE__} = sub {
        my ($err) = @_;
        return if !defined($^S) || $^S;
        my $code = handle_error($err);
        exit($code);
    };
}

# Top-level CLI runner for .pl scripts: guarantees standardized STDERR output
# and exit codes strictly < 124 (never exiting 255 or arbitrary OS $!).
sub run_cli {
    my ($code_ref) = @_;
    my $ok = eval {
        $code_ref->();
        1;
    };
    if (!$ok) {
        my $err = $@;
        my $code = handle_error($err);
        exit($code);
    }
    exit(EX_OK);
}

1;
