
package EFI::Util::FASTA;

use strict;
use warnings;

use Exporter qw(import);

use EFI::Exception;
use EFI::ExitCodes qw(
    EX_NOINPUT
    EX_EFI_FASTA_SINGLE_SEQ
    EX_EFI_NUCLEOTIDE_SEQ
    EX_EFI_EMPTY_SOURCE
    EX_EFI_INVALID_QUERY_FORMAT
);

our @EXPORT_OK = qw(
    format_sequence
    sanitize_sequence
    read_fasta_file
    count_distinct_fasta_sequences
    validate_fasta_min_sequences
    validate_protein_sequence
    validate_protein_fasta
    validate_blast_query_file
);

my $NUCLEOTIDE_USER_MSG =
    "Nucleotide (DNA/RNA) sequence data was detected in your submission. " .
    "EFI-EST and EFI-GNT require amino acid (protein) sequences. " .
    "Please translate your sequence(s) to protein before resubmitting.";




sub format_sequence {
    my $sequenceId = shift;
    my $sequence = shift || "";

    $sequence =~ s/\s//gs;

    my $fasta = "";
    $fasta .= ">$sequenceId\n" if $sequenceId;
    my $lineLen = 80;

    while (length($sequence) > $lineLen) {
        $fasta .= substr($sequence, 0, $lineLen) . "\n";
        $sequence = substr($sequence, $lineLen);
    }

    $fasta .= $sequence . "\n";

    return $fasta;
}


sub sanitize_sequence {
    my $sequence = shift;
    my $removeHeader = shift || 0;

    my $header = "";
    while ($sequence =~ s/^ *>([^\r\n]+)[\r\n](.+)$/$2/s) {
        # Only save the first header
        $header = $1 if not $header;
    }
    $header =~ s/[\x00-\x08\x0B-\x0C\x0E-\x1F]/\|/g;
    $header = "" if $removeHeader;

    $sequence =~ s/\s//gs;
    $sequence =~ s/[^A-Z]//gis;

    return format_sequence($header, $sequence);
}


sub read_fasta_file {
    my $filePath = shift;

    my $seqId = "";
    my $sequences = {};

    open my $fh, "<", $filePath or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read FASTA file '$filePath': $!",
    );

    while (my $line = <$fh>) {
        chomp $line;
        if ($line =~ m/^>(.+)/) {
            $seqId = $1;
        } elsif ($line =~ m/\S/) {
            $sequences->{$seqId} .= $line;
        }
    }

    close $fh;

    return $sequences;
}


sub _normalize_fasta_header_key {
    my ($header, $index) = @_;
    $header //= "";
    $header =~ s/^\s+|\s+$//g;
    my ($token) = split /\s+/, $header;
    return "__anon_$index" unless defined $token && length($token);
    if ($token =~ /^(?:sp|tr)\|([A-Za-z0-9_-]+)\|/) {
        return uc($1);
    }
    return $token;
}


sub count_distinct_fasta_sequences {
    my ($filePath) = @_;

    open my $fh, "<", $filePath or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read FASTA file '$filePath': $!",
    );

    my %distinct;
    my $curHeader;
    my $curSeq = "";
    my $sawHeader = 0;
    my $idx = 0;

    while (my $line = <$fh>) {
        $line =~ s/[\r\n]+$//;
        next if $line =~ /^\s*$/;
        if ($line =~ /^>(.*)$/) {
            if (defined $curHeader && length($curSeq)) {
                my $key = _normalize_fasta_header_key($curHeader, $idx);
                $distinct{$key} = $curSeq;
            }
            $curHeader = $1;
            $curSeq = "";
            $sawHeader = 1;
            $idx++;
        } else {
            if (!$sawHeader) {
                $curHeader = "";
                $sawHeader = 1;
                $idx++;
            }
            (my $cleaned = uc($line)) =~ s/[\s\-\.]//g;
            $curSeq .= $cleaned;
        }
    }
    close $fh;

    if (defined $curHeader && length($curSeq)) {
        my $key = _normalize_fasta_header_key($curHeader, $idx);
        $distinct{$key} = $curSeq;
    }

    return scalar keys %distinct;
}


sub validate_fasta_min_sequences {
    my ($filePath, $minSeqs) = @_;
    $minSeqs //= 2;

    my $count = count_distinct_fasta_sequences($filePath);
    if ($count < $minSeqs) {
        if ($minSeqs >= 2) {
            my $msg = $count == 1
                ? "Your FASTA file contains only 1 non-empty distinct sequence. Option C (FASTA) requires at least 2 protein sequences to build a Sequence Similarity Network. To generate an SSN from a single sequence, please use Option A (Sequence BLAST)."
                : "Your FASTA file contains $count non-empty distinct sequences. Option C (FASTA) requires at least $minSeqs protein sequences to build a Sequence Similarity Network.";
            EFI::Exception->throw(
                code         => EX_EFI_FASTA_SINGLE_SEQ,
                message      => $msg,
                user_message => $msg,
            );
        }
        EFI::Exception->throw(
            code         => EX_EFI_EMPTY_SOURCE,
            message      => "Your FASTA file contains no non-empty sequences.",
            user_message => "Your FASTA file contains no non-empty sequences.",
        );
    }

    return $count;
}


sub validate_protein_sequence {
    my ($sequence, $label) = @_;
    return 1 unless defined $sequence;

    (my $seq = uc($sequence)) =~ s/[\s\-\.]//g;
    return 1 unless length($seq);

    if ($seq =~ /([^ACDEFGHIKLMNPQRSTVWYBXZJUO*])/) {
        my $bad = $1;
        my $ctx = (defined $label && length($label)) ? " in sequence '$label'" : "";
        my $msg = "Invalid non-IUPAC amino acid character '$bad' detected$ctx. " .
                  "EFI-EST and EFI-GNT require standard IUPAC amino acid (protein) sequences.";
        EFI::Exception->throw(
            code         => EX_EFI_NUCLEOTIDE_SEQ,
            message      => $msg,
            user_message => $msg,
        );
    }

    (my $residues = $seq) =~ s/\*//g;
    my $len = length($residues);
    if ($len >= 12) {
        my $ntCount = ($residues =~ tr/ACGTUN//);
        my $ratio = $ntCount / $len;
        my %distinctBases;
        while ($residues =~ /([ACGTU])/g) {
            $distinctBases{$1} = 1;
        }
        my $threshold = $len >= 20 ? 0.90 : 0.95;
        if ($ratio >= $threshold && scalar(keys %distinctBases) >= 3) {
            EFI::Exception->throw(
                code         => EX_EFI_NUCLEOTIDE_SEQ,
                message      => $NUCLEOTIDE_USER_MSG,
                user_message => $NUCLEOTIDE_USER_MSG,
            );
        }
    }

    return 1;
}


sub _parse_fasta_records {
    my ($filePath) = @_;

    open my $fh, "<", $filePath or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read FASTA file '$filePath': $!",
    );

    my @records;
    my $curHeader;
    my $curSeq = "";
    my $sawHeader = 0;

    while (my $line = <$fh>) {
        $line =~ s/[\r\n]+$//;
        next if $line =~ /^\s*$/;
        if ($line =~ /^>(.*)$/) {
            if (defined $curHeader) {
                push @records, [$curHeader, $curSeq];
            }
            $curHeader = $1;
            $curSeq = "";
            $sawHeader = 1;
        } else {
            if (!$sawHeader) {
                $curHeader = "";
                $sawHeader = 1;
            }
            (my $cleaned = uc($line)) =~ s/[\s\-\.]//g;
            $curSeq .= $cleaned;
        }
    }
    close $fh;

    if (defined $curHeader) {
        push @records, [$curHeader, $curSeq];
    }

    return \@records;
}


sub validate_protein_fasta {
    my ($filePath, $minSeqs) = @_;
    $minSeqs //= 2;

    my $records = _parse_fasta_records($filePath);
    my %distinct;
    my $idx = 0;

    for my $rec (@$records) {
        $idx++;
        my ($hdr, $seq) = @$rec;
        next unless length($seq);
        validate_protein_sequence($seq, length($hdr) ? $hdr : "record #$idx");
        my $key = _normalize_fasta_header_key($hdr, $idx);
        $distinct{$key} = $seq;
    }

    my $count = scalar keys %distinct;
    if ($count < $minSeqs) {
        if ($minSeqs >= 2) {
            my $msg = $count == 1
                ? "Your FASTA file contains only 1 non-empty distinct sequence. Option C (FASTA) requires at least 2 protein sequences to build a Sequence Similarity Network. To generate an SSN from a single sequence, please use Option A (Sequence BLAST)."
                : "Your FASTA file contains $count non-empty distinct sequences. Option C (FASTA) requires at least $minSeqs protein sequences to build a Sequence Similarity Network.";
            EFI::Exception->throw(
                code         => EX_EFI_FASTA_SINGLE_SEQ,
                message      => $msg,
                user_message => $msg,
            );
        }
        EFI::Exception->throw(
            code         => EX_EFI_EMPTY_SOURCE,
            message      => "Your FASTA file contains no non-empty sequences.",
            user_message => "Your FASTA file contains no non-empty sequences.",
        );
    }

    return $count;
}


sub validate_blast_query_file {
    my ($filePath) = @_;

    my $records = _parse_fasta_records($filePath);
    my @nonEmpty = grep { length($_->[1]) > 0 } @$records;

    if (scalar(@$records) > 1 || scalar(@nonEmpty) > 1) {
        my $n = scalar(@$records) > scalar(@nonEmpty) ? scalar(@$records) : scalar(@nonEmpty);
        my $msg = "Option A (Sequence BLAST) requires a single query sequence, but $n FASTA records were found. " .
                  "To submit multiple sequences, please use Option C (FASTA).";
        EFI::Exception->throw(
            code         => EX_EFI_INVALID_QUERY_FORMAT,
            message      => $msg,
            user_message => $msg,
        );
    }

    if (scalar(@nonEmpty) == 0) {
        my $msg = "BLAST query file is empty or contains no sequence data.";
        EFI::Exception->throw(
            code         => EX_EFI_INVALID_QUERY_FORMAT,
            message      => $msg,
            user_message => $msg,
        );
    }

    my ($hdr, $seq) = @{ $nonEmpty[0] };
    validate_protein_sequence($seq, length($hdr) ? $hdr : "BLAST query");
    return $seq;
}


1;
__END__

=head1 EFI::Util::FASTA

=head2 NAME

B<EFI::Util::FASTA> - Perl module with utility functions for FASTA sequences

=head2 SYNOPSIS

    use EFI::Util::FASTA qw(format_sequence);

    my $id = "B0SS77";
    my $seq = "MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDP" .
              "SGKTEIEFLQEFNKANAIVSPSEPADISQMGFLSAFLGLHGGAGEDGRIQGFLDTLGIPHTG" .
              "SGVLASSLAMDKYRANILFEAMGIPVAPFLELEKGKTDPRKTLLNLSFSYPVFIKPTLGGSS" .
              "VNTGMAKTAEEAMTLVDKIFVTDDRVLVQKLVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP" .
              "KSEFFDFEAKYTKGASEEITPAPVGDEVTKTLQEYTLRCHEILGCKGYSRTDFIISDGVPYV" .
              "LETNTLPGMTGTSLIPQQAKALGINMKDVFTWLLEISLS";
    my $fasta = format_sequence($id, $seq);

    my $seq = "MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDP" .
              ".....AK+AEEAMTLVD------DRVLVQKLVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP";
    my $fasta = sanitize_sequence($seq);

    my $file = "...";
    my $sequences = read_fasta_file($file);


=head2 DESCRIPTION

B<EFI::Util::FASTA> is a utility module that provides functions for handling
FASTA sequences.


=head2 METHODS

=head3 C<format_sequence($sequenceId, $sequence)>

Formats the input protein sequence to a sequence in a standard FASTA format,
wrapping the sequence so that each line is no more than 80 characters in
length.

=head4 Parameters

=over

=item C<$sequenceId>

The protein sequence ID that will form part of the FASTA sequence header.
If no ID is present then the sequence is formatted without a header.

=item C<$sequence>

The protein sequence to format.

=back

=head4 Returns

A FASTA-formatted string.

=head4 Example Usage

    my $id = "B0SS77";
    my $seq = "MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDP" .
              "SGKTEIEFLQEFNKANAIVSPSEPADISQMGFLSAFLGLHGGAGEDGRIQGFLDTLGIPHTG" .
              "SGVLASSLAMDKYRANILFEAMGIPVAPFLELEKGKTDPRKTLLNLSFSYPVFIKPTLGGSS" .
              "VNTGMAKTAEEAMTLVDKIFVTDDRVLVQKLVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP" .
              "KSEFFDFEAKYTKGASEEITPAPVGDEVTKTLQEYTLRCHEILGCKGYSRTDFIISDGVPYV" .
              "LETNTLPGMTGTSLIPQQAKALGINMKDVFTWLLEISLS";
    my $fasta = format_sequence($id, $seq);

This results in the following string that is returned:

    >B0SS77
    MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDPSGKTEIEFLQEFNKANAI
    VSPSEPADISQMGFLSAFLGLHGGAGEDGRIQGFLDTLGIPHTGSGVLASSLAMDKYRANILFEAMGIPVAPFLELEKGK
    TDPRKTLLNLSFSYPVFIKPTLGGSSVNTGMAKTAEEAMTLVDKIFVTDDRVLVQKLVSGTEVSIGVLEKPEGKKRNPFP
    LVPTEIRPKSEFFDFEAKYTKGASEEITPAPVGDEVTKTLQEYTLRCHEILGCKGYSRTDFIISDGVPYVLETNTLPGMT
    GTSLIPQQAKALGINMKDVFTWLLEISLS


=head3 C<sanitize_sequence($sequence)>

Remove any invalid characters from a protein sequence (e.g. from a FASTA file).
The returned value is also formatted into a FASTA-standard sequence using
C<format_sequence>.  Any FASTA headers that are present in the sequence are
retained unless the C<$removeHeader> flag is provited.

=head4 Parameters

=over

=item C<$sequence>

The protein sequence to sanitize and format.

=item C<$removeHeader>

Determines if the header is removed before sanitization and formatting.

=back

=head4 Returns

A FASTA-formatted string.

=head4 Example Usage

    my $seq = ">SEQ_ID....\n" .
              ">SEQ_ID2\n" .
              "MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDP" .
              ".....AK+AEEAMTLVD------DRVLVQKLVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP";
    my $fasta = sanitize_sequence($seq);

This results in the following string:

    >SEQ_ID...
    MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDPAKAEEAMTLVDDRVLVQK
    LVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP

If the user requests header removal, then giving an input of:

    my $seq = ">SEQ_ID....\n" .
              ">SEQ_ID2\n" .
              "MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDP" .
              ".....AK+AEEAMTLVD------DRVLVQKLVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP";
    my $fasta = sanitize_sequence($seq, 1);

Results in the following string:

    MSKIKIALLFGGISGEHIISVRSSAFIFATIDREKYDVCPVYINPNGKFWIPTVSEPIYPDPAKAEEAMTLVDDRVLVQK
    LVSGTEVSIGVLEKPEGKKRNPFPLVPTEIRP


=head3 C<read_fasta_file($fastaFile)>

Reads a FASTA file into a hash ref.  Dies if the file could not be opened.

=head4 Parameters

=over

=item C<$fastaFile>

Path to fasta file.

=back

=head4 Returns

A hash ref that maps sequence ID to sequence.

=head4 Example Usage

    my $file = "...";
    my $sequences = read_fasta_file($file);

    my @ids = keys %$sequences;
    print "Sequence IDs are: ", join(",", @ids), "\n";


=cut

