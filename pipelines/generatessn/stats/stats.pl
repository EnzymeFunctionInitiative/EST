#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_CANTCREAT);

run_cli(sub {
    my ($runDir, $out);
    my $result = GetOptions(
        "run-dir=s" => \$runDir,
        "out=s"     => \$out,
    );

    if (!$result || !$runDir || !$out) {
        EFI::Exception->throw(
            code    => EX_USAGE,
            message => "Usage: stats.pl --run-dir <DIR> --out <FILE>",
        );
    }
    if (!-d $runDir) {
        EFI::Exception->throw(
            code    => EX_NOINPUT,
            message => "Run directory '$runDir' does not exist",
        );
    }

    open(my $outFh, ">", $out) or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Cannot write to stats file '$out': $!",
    );
    print $outFh "File\tNodes\tEdges\tSize (bytes)\n";

    my ($fullFile) = glob("$runDir/*full_ssn*");
    print $outFh saveFile($fullFile, 1) if $fullFile && -f $fullFile;

    foreach my $filePath (sort { $b cmp $a } glob("$runDir/*")) {
        if ($filePath =~ /\.xgmml$/) {
            if (-s $filePath) {
                if ($filePath !~ /full_ssn\.xgmml/) {
                    print $outFh saveFile($filePath, 0);
                }
            } else {
                (my $filename = $filePath) =~ s%^.*/([^/]+)$%$1%;
                print $outFh "$filename\t0\t0\t0\n";
            }
        }
    }

    close $outFh;

    open(my $doneFh, ">", "$out.completed") or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Cannot create completion marker '$out.completed': $!",
    );
    close $doneFh;
});


sub saveFile {
    my ($filePath, $isFull) = @_;

    my $size = -s $filePath;
    my $nodes = 0;
    my $edges = 0;
    my $firstLine;

    open(my $fh, "<", $filePath) or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read SSN file '$filePath': $!",
    );
    while (my $line = <$fh>) {
        $firstLine = $line if not defined $firstLine;
        $nodes++ if $line =~ /^  <node/;
        $edges++ if $line =~ /^  <edge/;
    }
    close $fh;

    if ($edges == 0 && defined $firstLine) {
        chomp $firstLine;
        $firstLine =~ s/^.*\((\d+)\).*$/$1/;
        $edges = ($firstLine and $firstLine !~ m/\D/) ? $firstLine : 0;
    }

    if ($nodes == 0) {
        $size = 0;
    }

    (my $filename = $filePath) =~ s%^.*/([^/]+)$%$1%;

    return "$filename\t$nodes\t$edges\t$size\n";
}


