
use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_CANTCREAT);


my ($searchAa, $msaDir, $logoDir, $countFile, $pctFile, $conThreshold, $nodeCountFile);

run_cli(sub {
    my $result = GetOptions(
        "msa-dir=s"         => \$msaDir,
        "logo-dir=s"        => \$logoDir,
        "aa=s"              => \$searchAa,
        "count-file=s"      => \$countFile,
        "pct-file=s"        => \$pctFile,
        "threshold=s"       => \$conThreshold,
        "node-count-file=s" => \$nodeCountFile,
    );

    if (!$result) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid command-line options");
    }
    if (not $msaDir) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --msa-dir argument");
    }
    if (not -d $msaDir) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "MSA directory '$msaDir' does not exist");
    }
    if (not $logoDir) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --logo-dir argument");
    }
    if (not -d $logoDir) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Logo directory '$logoDir' does not exist");
    }
    if (not $searchAa) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --aa argument");
    }
    if (not $countFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --count-file argument");
    }
    if (not $pctFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --pct-file argument");
    }

    $conThreshold = 1 if not $conThreshold;

    my %nodeCount;
    if ($nodeCountFile) {
        loadNodeCountFile(\%nodeCount, $nodeCountFile);
    }

    my @files = glob("$msaDir/*.afa");

    my @data;

    foreach my $msa (@files) {
        my $numSeq = countFastaHeaders($msa);

        print STDERR "WARNING: $msa had no sequences in it\n" and next if not $numSeq;

        (my $name = $msa) =~ s/^.*?([^\/]+)\.afa$/$1/;
        my $logo = "$logoDir/$name.txt";
        my $logoData = parseLogo($logo, $numSeq, $conThreshold);

        (my $clusterNum = $name) =~ s/^.*?(\d+).*?$/$1/;
        my $numSsnNodes = $nodeCount{$name} ? $nodeCount{$name} : 0;
        push @data, {cluster_num => $clusterNum, num_seq => $numSeq, num_residue => scalar @$logoData, num_ssn => $numSsnNodes, data => $logoData};
    }


    open my $countFh, ">", $countFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to count file '$countFile': $!",
    );
    open my $pctFh, ">", $pctFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to pct file '$pctFile': $!",
    );

    print $countFh join("\t", "Cluster number", "Number of residues", "Number of nodes in SSN", "Number of unique sequences", "Positions..."), "\n";
    print $pctFh join("\t", "Cluster number", "Number of residues", "Number of nodes in SSN", "Number of unique sequences", "Percentages..."), "\n";

    my @sorted = sort { $b->{num_residue} <=> $a->{num_residue} or $a->{cluster_num} <=> $b->{cluster_num} } @data;

    foreach my $row (@sorted) {
        my @idx = map { $_->[0] } @{$row->{data}};
        my @vals = map { $_->[1] } @{$row->{data}};
        # If you change the number of cols here you need to modify collect_aa_ids.pl as well.
        print $countFh join("\t", $row->{cluster_num}, $row->{num_residue}, $row->{num_ssn}, $row->{num_seq}, @idx), "\n";
        print $pctFh join("\t", $row->{cluster_num}, $row->{num_residue}, $row->{num_ssn}, $row->{num_seq}, @vals), "\n";
    }

    close $countFh;
    close $pctFh;
});


sub countFastaHeaders {
    my $file = shift;
    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read MSA file '$file': $!",
    );
    my $count = 0;
    while (my $line = <$fh>) {
        $count++ if $line =~ /^>/;
    }
    close $fh;
    return $count;
}


sub loadNodeCountFile {
    my $list = shift;
    my $file = shift;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read node count file '$file': $!",
    );

    while (<$fh>) {
        chomp;
        my ($num, $size) = split(m/\t/);
        $list->{$num} = $size;
    }

    close $fh;
}


sub parseLogo {
    my $file = shift;
    my $numSeq = shift;
    my $conThresh = shift;

    my @data;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read logo file '$file': $!",
    );

    my @aas = ("A", "C", "D", "E", "F", "G", "H", "I", "K", "L", "M", "N", "P", "Q", "R", "S", "T", "V", "W", "Y");
    my $idx = 0;
    for (my $i = 0; $i < scalar @aas; $i++) {
        $idx = $i and last if $aas[$i] eq $searchAa;
    }

    # col# AAs Entropy Low High Weight
    while (<$fh>) {
        chomp;
        next if m/^#/;
        my ($colNum, @parts) = split(m/\t/);
        $colNum =~ s/\D//g;
        @parts = @parts[0..19];
        
        my $colVal = $parts[$idx];
        my $pctVal = int($colVal * 100 / $numSeq + 0.5);
        if ($pctVal >= $conThresh) {
            push @data, [$colNum, $pctVal];
        }

        #my ($max, $idx, $sum) = getMaxIndex(\@parts);
        #if ($aas[$idx] eq $searchAa) {
        #    my $val = int($max * 100 / $numSeq + 0.5);
        #    print "$file $max $numSeq $val\n";
        #    if ($val >= $conThresh) {
        #        push @data, [$colNum, $val];
        #    }
        #}
    }

    close $fh;

    return \@data;
}



sub getMaxIndex {
    my $p = shift;
    my @parts = @$p;
    my $max = -1;
    my $maxIdx = 0;
    my $sum = 0;
    for (my $i = 0; $i < scalar @parts; $i++) {
        if ($parts[$i] > $max) {
            $maxIdx = $i;
            $max = $parts[$i];
        }
        $sum += $parts[$i];
    }
    return ($max, $maxIdx, $sum);
}



