
package EFI::Import::SequenceDB;

use strict;
use warnings;

use Capture::Tiny qw(capture);

use Cwd qw(abs_path);
use File::Basename qw(dirname);
use lib dirname(abs_path(__FILE__)) . "/../.."; # Global libs

use EFI::Data::LengthHistogram;
use EFI::Exception;
use EFI::ExitCodes qw(EX_NOINPUT EX_UNAVAILABLE EX_SOFTWARE EX_CANTCREAT EX_IOERR);
use EFI::Util::FASTA qw(format_sequence);


sub new {
    my $class = shift;
    my %args = @_;

    my $self = {};
    bless($self, $class);

    $self->{batch_size} = 500; # How many IDs to provide to the FASTA command since we divide up into chunks
    $self->{fasta_db} = $args{fasta_db} // EFI::Exception->throw(
        code    => EX_SOFTWARE,
        message => "Fatal error: unable to set up database: missing fasta db arg",
    );

    return $self;
}


sub _is_only_missing_entries_error {
    my ($fastaErr) = @_;
    return 0 unless defined $fastaErr;

    my @lines = grep { /\S/ } split /\r?\n/, $fastaErr;
    return 0 unless @lines;

    for my $line (@lines) {
        return 0 unless $line =~ /^\s*\[fastacmd\]\s+ERROR:\s+Entry\s+"[^"]*"\s+not\s+found\s*$/;
    }

    return 1;
}


# Retrieve sequences from the BLAST database and populate the $seqData structure (namely the {seq} key)
sub getSequences {
    my $self = shift;
    my $idFile = shift;
    my $fastaFile = shift;
    my $domainIdMap = shift || {}; # optional
    my $userSequences = shift || {};

    my $tempFasta = "$fastaFile.tmp";

    my ($tempIdFile, $domains, $allInputIds) = $self->parseIdFile($idFile);

    my @parms = ("fastacmd", "-d", $self->{fasta_db}, "-i", $tempIdFile, "-o", $tempFasta);
    my $exitStatus = 0;
    my ($fastacmdOutput, $fastaErr) = capture {
        $exitStatus = system(@parms);
    };

    if ($exitStatus == -1) {
        unlink($tempIdFile) if -e $tempIdFile;
        EFI::Exception->throw(
            code    => EX_UNAVAILABLE,
            message => "Failed to execute 'fastacmd': $!",
        );
    }

    my $sig = $exitStatus & 127;
    my $rc  = $exitStatus >> 8;
    my $onlyMissingEntries = ($sig == 0 && $rc != 0 && _is_only_missing_entries_error($fastaErr));

    if ($sig != 0 || ($rc != 0 && !$onlyMissingEntries) || ($rc == 0 && not -e $tempFasta)) {
        unlink($tempFasta) if -e $tempFasta;
        unlink($tempIdFile) if -e $tempIdFile;
        chomp($fastaErr) if defined $fastaErr;
        my $statusDesc = $sig ? "signal $sig" : "exit $rc";
        EFI::Exception->throw(
            code    => EX_IOERR,
            message => "fastacmd failed ($statusDesc) for database '$self->{fasta_db}': " . ($fastaErr || "no output generated"),
        );
    }

    my $processedIds;
    if (-e $tempFasta) {
        $processedIds = $self->convertSequences($tempFasta, $fastaFile, keys %$domainIdMap ? $domainIdMap : $domains, $userSequences);
    } else {
        open my $out, ">", $fastaFile or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Unable to write to '$fastaFile' fasta file: $!",
        );
        close $out;
        $processedIds = {};
    }

    $self->writeUserSequences($fastaFile, $allInputIds, $processedIds, $userSequences);

    unlink($tempFasta) if -e $tempFasta;
    unlink($tempIdFile) if -e $tempIdFile;

    return scalar keys %$processedIds;
}


sub parseIdFile {
    my $self = shift;
    my $idFile = shift;

    my $tempIdFile = "$idFile.tmp";

    open my $in, "<", $idFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read input ID file '$idFile': $!",
    );
    open my $out, ">", $tempIdFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to temp ID file '$tempIdFile': $!",
    );

    my $domains = {};
    my %ids;

    while (my $line = <$in>) {
        chomp($line);
        my ($id, @p) = split(m/:/, $line);
        if (@p == 2) {
            push @{ $domains->{$id} }, [@p];
            $out->print("$id\n") if not exists $ids{$id};
        } else {
            $out->print("$line\n") if not exists $ids{$id};
        }
        $ids{$id} = undef;
    }

    close $out;
    close $in;

    return $tempIdFile, $domains, \%ids;
}


sub writeUserSequences {
    my $self = shift;
    my $fastaFile = shift;
    my $allInputIds = shift;
    my $processedIds = shift;
    my $userSequences = shift;

    open my $out, ">>", $fastaFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to append to '$fastaFile' fasta file: $!",
    );

    foreach my $id (sort keys %$allInputIds) {
        if (not exists $processedIds->{$id} and $userSequences->{$id}) {
            my $fasta = format_sequence($id, $userSequences->{$id});
            $out->print($fasta);
        }
    }

    close $out;
}


sub convertSequences {
    my $self = shift;
    my $input = shift;
    my $output = shift;
    my $domains = shift;
    my $userSequences = shift;

    open my $in, "<", $input or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read '$input' fasta file: $!",
    );

    my %data;
    my $curId = "";

    while (my $line = <$in>) {
        chomp($line);
        if ($line =~ m/^>(\w\w\|)?([A-Za-z0-9_\.]+).*?$/) {
            $curId = $2;
        } elsif ($line !~ m/^\s*$/) {
            $data{$curId} .= $line;
        }
    }

    close $in;

    open my $out, ">", $output or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to '$output' fasta file: $!",
    );

    my %processedIds;

    foreach my $id (sort keys %data) {
        if ($domains->{$id}) {
            my $sequence = $data{$id};
            foreach my $domain (@{ $domains->{$id} }) {
                my $start = $domain->[0];
                my $end = $domain->[1];
                my $len = $end - $start;

                my $seq = substr($sequence, $start - 1, $len + 1);
                my $fasta = format_sequence("$id:$start:$end", $seq);
                $out->print($fasta);
            }
        } elsif ($userSequences->{$id}) {
            my $fasta = format_sequence($id, $userSequences->{$id});
            $out->print($fasta);
        } else {
            my $fasta = format_sequence($id, $data{$id});
            $out->print($fasta);
        }
        $processedIds{$id} = undef;
    }

    close $out;

    return \%processedIds;
}


1;
__END__

=head1 EFI::Import::SequenceDB

=head2 NAME

B<EFI::Import::SequenceDB> - Perl utility module for obtaining sequence data from a FASTA database

=head2 SYNOPSIS

    use EFI::Import::SequenceDB;

    my $fastaDbPath = "/path/to/blast/fastadb";

    my $seqDb = new EFI::Import::SequenceDB(fasta_db => $fastaDbPath);

    my $domainIdMap = {};
    my $numIds = $seqDb->getSequences($inputIdsFile, $outputFile, $domainIdMap);


=head2 DESCRIPTION

B<EFI::Import::SequenceDB> is a Perl module for retrieving protein sequence data from a FASTA
database.  The input is a file that contains a list of IDs and the output is a single FASTA
file.  Domain regions can be optionally specified.

=head2 METHODS

=head3 C<new(fasta_db =E<gt> $fastaDbPath)>

=head4 Parameters

=over

=item C<fasta_db>

Path to a BLAST FASTA database or FASTA file.

=back

=head4 Returns

Returns an object.


=head3 C<getSequences($inputIdsFile, $outputFile, $domainIdMap)>

Retrieves the sequences using C<fastacmd> from the BLAST toolkit.  The input is a file
containing a list of sequence IDs and the output is stored in the C<$outputFile>.
If a domain map is specified (via a hash ref), then the regions that are specified in
the mapping are used to extract a subset of the entire sequence.  If the map is not
specified but the IDs in the input IDs file contain region indices, then the regions
in the ID are used to extract a subset of the entire sequence.  A line in the
C<$inputIdsFile> that contains domain regions will look like C<B0SS77:42:67>.

=head4 Parameters

=over

=item C<$inputIdsFile>

Path to a file containing the IDs.  They can optionally include domain regions.
If domains are specified, then multiple instances of the same ID may occur with
different regions.

=item C<$outputFile>

Path to the file to store FASTA data into.

=item C<$domainIdMap>

If specified, this will be used to extract domains from the sequences.  This is a hash
ref containing array refs, e.g.

    {
        "ID" => [
            [start1, end1],
            [start2, end2]
        ],
        "ID2" => [
            [start, end]
        ],
        ...
    }

=back

=head4 Returns

Returns the number of IDs that were actually retrieved (may be less than what was
input if IDs in the input file are not contained in the database).

=head4 Example Usage

    my $domainIdMap = {};
    my $numIds = $seqDb->getSequences($inputIdsFile, $outputFile, $domainIdMap);
    print "$numIds were retrieved\n";


=cut

