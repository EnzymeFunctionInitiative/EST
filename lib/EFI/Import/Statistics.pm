
package EFI::Import::Statistics;

use strict;
use warnings;

use JSON;

use EFI::Exception;
use EFI::ExitCodes qw(EX_NOINPUT EX_DATAERR EX_CANTCREAT);


sub new {
    my $class = shift;
    my %args = @_;

    my $self = {stats => {}};
    bless($self, $class);

    return $self;
}


sub addValue {
    my $self = shift;
    my $key = shift;
    my $val = shift;
    $self->{stats}->{$key} = $val;
}


sub getValue {
    my $self = shift;
    my $key = shift;
    return $self->{stats}->{$key} // 0;
}


sub save {
    my $self = shift;
    my $outputFile = shift;

    my $json = JSON->new->allow_nonref->pretty->encode($self->{stats});

    open my $fh, ">", $outputFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to statistics file '$outputFile': $!",
    );
    $fh->print($json);
    close $fh;
}


sub load {
    my $self = shift;
    my $inputFile = shift;

    if (not -f $inputFile) {
        $self->{stats} = {};
        return;
    }

    my $inputData = "";
    open my $fh, "<", $inputFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read statistics file '$inputFile': $!",
    );
    while (my $line = <$fh>) {
        chomp $line;
        $inputData .= $line;
    }
    close $fh;

    my $data = eval { JSON->new->decode($inputData) };
    if ($@ || ref($data) ne "HASH") {
        EFI::Exception->throw(
            code    => EX_DATAERR,
            message => "Invalid JSON in statistics file '$inputFile': " . ($@ || "expected JSON object"),
        );
    }

    $self->{stats} = $data;
}


sub getMapping {
    return {
        total => "Total",
        family => "Family",
        family_overlap => "FamilyOverlap",
        uniref_overlap => "UniRefOverlap",
        user => "User",
        num_matched => "UserMatched",
        num_unmatched => "UserUnmatched",
        num_full_family => "FullFamily",
        num_headers => "FastaNumHeaders",
        num_blast_retr => "BlastRetrieved",
    };
}


1;

