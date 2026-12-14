
package EFI::Util::ShortBRED;

use strict;
use warnings;

use Exporter qw(import);
use EFI::Exception;
use EFI::ExitCodes qw(EX_NOINPUT EX_CONFIG);
our @EXPORT_OK = qw(parse_metagenome_info parse_shortbred_cdhit_table);


sub parse_metagenome_info {
    my $db = shift;

    if (-d $db) {
        my $listingFile = "$db/db.list";
        if (not -f $listingFile) {
            EFI::Exception->throw(
                code    => EX_CONFIG,
                message => "Unable to find $db listing file at '$listingFile'",
            );
        }
        $db = $listingFile;
    }

    # If the db that is passed is not a file, then assume it contains metadata, and look
    # for the list file that contains the sample IDs and metadata
    elsif (not -f $db) {
        $db = "$db.list";
        if (not -f $db) {
            EFI::Exception->throw(
                code    => EX_NOINPUT,
                message => "Unable to find metagenome listing file '$db'",
            );
        }
    }

    open my $fh, "<", $db or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read database metadata listing '$db': $!",
    );

    my %headers; # This maps column index to column name (e.g. { 0 => "sample_id", 1 => "body_site", 2 => "gender" })
    my %metadata;

    while (my $line = <$fh>) {
        chomp $line;
        next if not $line;

        if (not %headers) {
            my $i = 0;
            # Map column index to column name
            %headers = map { $i++ => $_ } split(m/\t/, $line);
            next;
        }

        my ($id, @parts) = split(m/\t/, $line);
        # Assign a hash ref mapping column name to value (e.g. { "body_site" => "tongue", "gender" => "female" })
        my %data = map { $headers{$_ + 1} => $parts[$_] } 0..$#parts;
        $metadata{$id} = \%data;
    }

    close $fh;

    return \%metadata;
}


sub parse_shortbred_cdhit_table {
    my $file = shift;

    my $info = {representatives => {}, members => {}};

    open my $fh, "<", $file or warn "Unable to read CD-HIT results table $file: $!";

    while (<$fh>) {
        chomp;
        my ($cluster, $seed, $id) = split(m/\t/);
        $info->{members}->{$id} = $seed;
        push(@{$info->{representatives}->{$seed}}, $id);
    }

    close $fh;

    return $info;
}


1;
__END__

=head1 EFI::Util::ShortBRED

=head2 NAME

B<EFI::Util::ShortBRED> - Perl utility module for CGFP (ShortBRED)

=head2 SYNOPSIS

    use EFI::Util::ShortBRED qw(parse_metagenome_info parse_shortbred_cdhit_table);

    my $metagenomeDb = "/path/to/metagenome_db.list";
    my $info = parse_metagenome_info($metagenomeDb);

    my $cdhitTable = "cdhit.tab"; # Output from ShortBRED-Identify
    my $data = parse_shortbred_cdhit_table($cdhitTable);


=head2 DESCRIPTION

B<EFI::Util::ShortBRED> is a utility module that provides functions for parsing ShortBRED
outputs and metagenome databases.

=head2 METHODS

=head3 C<parse_metagenome_info($dbPath)>

Parses a metagenome database from the specified path.  The metagenome database consists of a
directory with metagenome FASTA files and a metadata file that maps metagenome samples to
metadata such as body site and gender.

The metagenome metadata file should contain at least one column, the first of which is the
metagenome ID.  Any additional columns are assumed to be metadata.  For example:

    sample_id       body_site       gender
    SRS011132       anterior_nares  Male
    SRS011263       anterior_nares  Female

The data returned from this function in this example is as follows:

    {
        "SRS011132" => {
            "body_site" => "anterior_nares",
            "gender" => "Male"
        },
        "SRS011263" => {
            "body_site" => "anterior_nares",
            "gender" => "Female"
        }
    }

=head4 Parameters

=over

=item C<$dbPath>

The provided parameter can either be the full path to the
metagenome directory, the path to a metagenome metadata file base, or the path to a listing file
listing all of the metadata for the given directory.

=over

=item Metagenome directory

If the path is a metagenome directory, then a file called C<db.list> is looked for.  If that file
does not exist the function dies.

=item Metagenome metadata file base

If the path is something like C</path/to/metagenome/hmp.db> and that file does not exist, then
it is assumed that C<hmp.db> is a root of database metadata, and the listing file that will be
parsed is C</path/to/metagenome/hmp.db.list>.  If that C<.list> file does not exist, then the
function dies.

=item Listing file path

If the path is directly the listing file containing the mapping of sample ID to metadata, then
that file is parsed directly.

=back

=back

=head4 Returns

Hash ref containing metagenome metadata

=head4 Example Usage

    my $dbDir = "/path/to/db/dir"
    my $info = parse_metagenome_info($dbDir); # Look for "$dbDir/db.list"

    my $dbBaseName = "/path/to/db/dir/hmp.db";
    my $info = parse_metagenome_info($dbBaseName); # Look for "$dbBaseName.list"

    my $dbListing = "/path/to/db/dir/hmp.db.list";
    my $info = parse_metagenome_info($dbListing);


=head3 C<parse_shortbred_cdhit_table($cdhitTableFile)>

Parse a CD-HIT results table that was created by the CGFP-Identify workflow.  This file was
generated using a CD-HIT .clstr file output from CD-HIT by ShortBRED.

=head4 Parameters

=over

=item C<$cdhitTableFile>

Tab separated file containing results

=back

=head4 Returns

Hash ref containing mapping of representative and member sequence IDs

=head4 Example Usage

    my $cdhitTableFile = "cdhit.tab";
    my $data = parse_shortbred_cdhit_table($cdhitTableFile);

    # Result is
    # {
    #     members => {
    #         "SEQID1" => "REPID1",
    #         "SEQID2" => "REPID1",
    #         "SEQID3" => "REPID2"
    #     },
    #     representatives => {
    #         "REPID1" => ["SEQID1", "SEQID2"],
    #         "REPID2" => ["SEQID3"]
    #     }
    # }

=cut

