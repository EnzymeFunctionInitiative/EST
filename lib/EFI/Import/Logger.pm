
package EFI::Import::Logger;

use strict;
use warnings;

use EFI::Exception;
use EFI::ExitCodes qw(EX_CANTCREAT);


sub new {
    my $class = shift;
    my %args = @_;

    my $self = {};
    bless($self, $class);

    if ($args{file}) {
        open my $fh, ">>", $args{file} or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Unable to open log file '$args{file}' for writing: $!",
        );
        $self->{out_fh} = $fh;
        $self->{err_fh} = $fh;
    } else {
        $self->{out_fh} = \*STDOUT;
        $self->{err_fh} = \*STDERR;
    }

    $self->{indent} = $ENV{LOG_INDENT} // 0;

    return $self;
}


sub message {
    my $self = shift;
    my $msg = shift || "";
    $self->write("$msg\n", $self->{out_fh});
}


sub error {
    my $self = shift;
    my $msg = join("\n", @_);
    $msg = "Error" if not $msg;
    $self->write("[ERROR] $msg\n", $self->{err_fh});
}


sub warning {
    my $self = shift;
    my $msg = join("\n", @_);
    $msg = "Warning" if not $msg;
    $self->write("[WARNING] $msg\n", $self->{err_fh});
}


sub write {
    my $self = shift;
    my $msg = shift || "";
    my $fh = shift || $self->{out_fh};
    my $indent = $self->{indent} ? (" "x$self->{indent}) : "";
    $fh->print("$indent$msg");
}


1;

