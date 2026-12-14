
use strict;
use warnings;

use FindBin;
use JSON;

use lib "$FindBin::Bin/../../../lib";

use EFI::Database;
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_CANTCREAT);
use EFI::Import::Config::Sunburst;
use EFI::Sequence::Collection;
use EFI::Sunburst::Data;


run_cli(sub {
    my $optionParser = new EFI::Import::Config::Sunburst();
    my ($status, $help) = $optionParser->validateOptions();
    if ($help) {
        if ($status) {
            print "$help\n";
            exit(EX_OK);
        }
        print STDERR "$help\n";
        exit(EX_USAGE);
    }
    my $opts = $optionParser->getOptions();


    my $efiDb = new EFI::Database(config => $opts->{efi_config_file}, db_name => $opts->{efi_db});
    my $dbh = $efiDb->getHandle();
    if (not $dbh) {
        EFI::Exception->throw(
            code    => $efiDb->getErrorCode(),
            message => "Error connecting to database '$opts->{efi_db}': " . $efiDb->getError(),
        );
    }


    my $seqData = new EFI::Sequence::Collection();
    $seqData->load($opts->{sequence_meta_file}, $opts->{accession_table_file});


    my $creator = new EFI::Sunburst::Data(dbh => $dbh);

    my ($sbData) = $creator->getSunburstTaxonomy($seqData);


    saveToJson($sbData, $opts->{sunburst_data_file}, $opts->{sunburst_stats_file}, $opts->{pretty_print});
});


sub saveToJson {
    my $data = shift;
    my $outputFile = shift;
    my $statsFile = shift;
    my $prettyPrint = shift;

    $data = {
        data => $data,
    };

    open my $fh, ">", $outputFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Cannot write sunburst data file '$outputFile': $!",
    );

    my $json = JSON->new->canonical(1);
    if ($prettyPrint) {
        $fh->print($json->pretty->encode($data));
    } else {
        $fh->print($json->encode($data));
    }

    close $fh;

    if ($statsFile) {
        open my $sfh, ">", $statsFile or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Cannot write sunburst stats file '$statsFile': $!",
        );
        my $out = {
            num_sunburst_ids => $data->{data}->{nq},
            num_sunburst_species => $data->{data}->{ns},
        };

        $sfh->print($json->pretty->encode($out));

        close $sfh;
    }

}




1;
__END__

=head1 get_sunburst_data.pl

=head2 NAME

B<get_sunburst_data.pl> - obtain taxonomic data for the input sequences for sunburst diagrams

=head2 SYNOPSIS

    get_sunburst_data.pl --efi-config <EFI_CONFIG_FILE> --efi-db <EFI_DB_FILE>
        [--sequence-meta-file <FILE> --accession-table-file <FILE> --sunburst-data-file <FILE>
        --pretty-print]

=head2 DESCRIPTION

This script takes output from the C<filter_ids.pl> process in the EST pipeline and retrieves
taxonomic information for every sequence in the input.  See B<EFI::Sunburst::Data> for a
description of the output data.


=head3 Arguments

=over

=item C<--efi-config> (required)

The path to the config file used for the database.

=item C<--efi-db> (required)

The path to the SQLite database file or the name of a MySQL/MariaDB database.  The database
connection parameters are specified in the C<--efi-config> file.

=item C<--sequence-meta-file> (required, default value)

Path to the file containing sequence metadata, such as sequence source.
Defaults to C<sequence_metadata.tab> in the current directory if not specified.

=item C<--accession-table-file> (required, default value)

Path to the file containing the accession ID mapping table.
Defaults to C<accession_table.tab> in the current directory if not specified.

=item C<--sunburst-data-file> (required, default value)

Path to the output file that will contain the JSON data necessary for the web UI to display
sunburst diagrams.
Defaults to C<sunburst_tax.json> in the current directory if not specified.

=item C<--sunburst-stats-file> (optional)

Path to the output file that will contain the statistics on the sequence set analyzed by the
taxonomy tool. If left undefined, this file will not be written.

=item C<--pretty-print> (optional)

Indicates if the JSON output should be human-readable.
Defaults to false (compact file format).

=back

