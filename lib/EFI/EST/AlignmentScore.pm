
package EFI::EST::AlignmentScore;

use strict;
use warnings;

use Exporter qw(import);
use EFI::Exception;
use EFI::ExitCodes qw(EX_DATAERR);

our @EXPORT_OK = qw(compute_ascore);


sub compute_ascore {
    my @parts = @_;
    if (scalar @parts < 7) {
        EFI::Exception->throw(
            code    => EX_DATAERR,
            message => "Invalid number of parts (" . scalar(@parts) . ") for computing alignment score (expected >= 7)",
        );
    }

    my ($qid, $sid, $pid, $alen, $bitscore, $qlen, $slen) = @parts;
    my $alignmentScore = int(
        -(log($qlen * $slen) / log(10))
            +
        $bitscore * log(2) / log(10)
    );

    return $alignmentScore;
}


1;

