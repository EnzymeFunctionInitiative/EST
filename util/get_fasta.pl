#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;
use Capture::Tiny qw(:all);

use lib "$FindBin::Bin/../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_UNAVAILABLE EX_CANTCREAT EX_IOERR EX_CONFIG);

my $blastDbPath;

run_cli(sub {
    my ($inputFile, $outputFile, $byCluster, $outputDir);
    my $result = GetOptions(
        "input=s"       => \$inputFile,
        "clusters"      => \$byCluster,
        "output=s"      => \$outputFile,
        "output-dir=s"  => \$outputDir,
    );

    if (!$result || !$inputFile) {
        EFI::Exception->throw(
            code    => EX_USAGE,
            message => "Usage: get_fasta.pl --input <file_containing_input_ids> --output <output_file>",
        );
    }

    $blastDbPath = $ENV{EFI_DB_DIR};
    if (not $blastDbPath) {
        EFI::Exception->throw(
            code    => EX_CONFIG,
            message => "No EFI_DB_DIR environment variable provided.",
        );
    }
    if (not -f $inputFile) {
        EFI::Exception->throw(
            code    => EX_NOINPUT,
            message => "Input file '$inputFile' does not exist.",
        );
    }

    print "Using blast database: $blastDbPath\n";

    my @ids;
    my %clusters;

    open my $fh, "<", $inputFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read input file '$inputFile': $!",
    );
    while (<$fh>) {
        chomp;
        next if not m/^[A-Z]/i;
        my ($id, $cluster) = split(m/\t/);
        push @ids, $id;
        push @{$clusters{$cluster}}, $id if $cluster and $byCluster;
    }
    close $fh;

    if ($byCluster) {
        foreach my $num (keys %clusters) {
            next if $num =~ m/^S/;
            my $dir = "$outputDir/cluster_$num";
            if (not -d $dir) {
                mkdir $dir or EFI::Exception->throw(
                    code    => EX_CANTCREAT,
                    message => "Unable to create directory '$dir': $!",
                );
            }
            my $file = "$dir/allsequences.fa";
            getFasta($file, @{$clusters{$num}});
        }
    } else {
        if (not $outputFile) {
            EFI::Exception->throw(code => EX_USAGE, message => "Missing required --output argument");
        }
        getFasta($outputFile, @ids);
    }
});


sub getFasta {
    my $outputFile = shift;
    my @ids = @_;

    open my $out, ">", $outputFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to open output file '$outputFile': $!",
    );

    while (scalar @ids) {
        print join(",", @ids), "\n";
        my $batchLine = join(",", splice(@ids, 0, 1000));
        my $status = 0;
        my ($fasta, $err) = capture {
            open my $pipe, "-|", "fastacmd", "-d", "$blastDbPath/combined.fasta", "-s", $batchLine or do {
                $status = -1;
                return;
            };
            local $/ = undef;
            my $data = <$pipe>;
            print $data if defined $data;
            close $pipe;
            $status = $?;
        };
        if ($status == -1 || ($status >> 8) == 127) {
            close $out;
            EFI::Exception->throw(
                code    => EX_UNAVAILABLE,
                message => "Failed to execute 'fastacmd': " . ($err || $!),
            );
        }
        if ($status != 0) {
            close $out;
            EFI::Exception->throw(
                code    => EX_IOERR,
                message => "fastacmd failed (exit " . ($status >> 8) . "): " . ($err || "unknown error"),
            );
        }
        my @lines = split(m/[\r\n]+/, $fasta);
        for (my $i = 0; $i <= $#lines; $i++) {
            if ($lines[$i] =~ m/^>[trsp]{2,2}\|([^\|]+)\|.*$/) {
                $lines[$i] = ">$1";
            }
        }
        $out->print(join("\n", @lines), "\n");
    }

    close $out;
}


