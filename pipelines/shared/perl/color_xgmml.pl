
use strict;
use warnings;

use Getopt::Long;
use FindBin;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_NOINPUT);
use EFI::Options;
use EFI::SSN::AttributeWriter;
use EFI::SSN::AttributeWriter::Handler::Color;
use EFI::SSN::Util::ID qw(parse_cluster_num_map parse_cluster_map_file);
use EFI::Util::Colors;
use EFI::Util::FileStats qw(save_stats);


run_cli(sub {
    # Exits if help is requested or errors are encountered
    my $opts = validateAndProcessOptions();


    my $colors = new EFI::Util::Colors(color_file => $opts->{cluster_color_map});
    my ($seqSizes, $nodeSizes) = parse_cluster_num_map($opts->{cluster_num_map});
    my $clusterSizes = {seq => $seqSizes, node => $nodeSizes};
    my ($clusterMapBySize, $clusterMapByNode) = parse_cluster_map_file($opts->{cluster_map});


    my $xwriter = new EFI::SSN::AttributeWriter(ssn => $opts->{ssn}, output_file => $opts->{color_ssn});


    my $colorHandler = new EFI::SSN::AttributeWriter::Handler::Color(cluster_map => {seq => $clusterMapBySize, node => $clusterMapByNode}, cluster_sizes => $clusterSizes, colors => $colors);
    $xwriter->addAttributeHandler($colorHandler);


    $xwriter->write();


    my $stats = $xwriter->getStats();
    my ($filename) = keys %$stats;

    if ($filename) {
        my %stats = ( file_stats => { color_ssn => $stats->{$filename} } );
        save_stats($opts->{stats}, \%stats) if $opts->{stats};
    }
});


















sub validateAndProcessOptions {

    my $desc = "Parses a SSN XGMML file and writes it to a new SSN file after coloring and numbering the nodes based on cluster.";

    my $optParser = new EFI::Options(app_name => $0, desc => $desc);

    $optParser->addOption("ssn=s", 1, "path to input XGMML (XML) SSN file", OPT_FILE);
    $optParser->addOption("color-ssn=s", 1, "path to output SSN (XGMML) file containing color metadata", OPT_FILE);
    $optParser->addOption("cluster-map=s", 1, "path to input file mapping node index (col 1) to cluster numbers (num by seq, num by nodes)", OPT_FILE);
    $optParser->addOption("cluster-num-map=s", 1, "path to input file containing the mapping of cluster number to cluster sizes", OPT_FILE);
    $optParser->addOption("cluster-color-map=s", 1, "path to input file mapping cluster number (sequence count) to a color", OPT_FILE);
    $optParser->addOption("stats=s", 0, "path to file to output SSN statistics to");

    if (not $optParser->parseOptions() or $optParser->wantHelp()) {
        if ($optParser->wantHelp()) {
            print $optParser->printHelp();
            exit(EX_OK);
        }
        print STDERR $optParser->printHelp();
        exit(EX_USAGE);
    }

    my $opts = $optParser->getOptions();

    my @errors;
    push @errors, "Error: invalid --ssn path '$opts->{ssn}'" if not -f $opts->{ssn};
    push @errors, "Error: invalid --cluster-map path '$opts->{cluster_map}'" if not -f $opts->{cluster_map};
    push @errors, "Error: invalid --cluster-num-map path '$opts->{cluster_num_map}'" if not -f $opts->{cluster_num_map};
    push @errors, "Error: invalid --cluster-color-map path '$opts->{cluster_color_map}'" if not -f $opts->{cluster_color_map};

    if (@errors) {
        print STDERR $optParser->printHelp(\@errors);
        exit(EX_NOINPUT);
    }

    return $opts;
}


1;
__END__

=head1 color_xgmml.pl

=head2 NAME

B<color_xgmml.pl> - read a SSN XGMML file and write it to a new file after adding color attributes

=head2 SYNOPSIS

    color_xgmml.pl --ssn <FILE> --color-ssn <FILE> --cluster-map <FILE> --cluster-num-map <FILE>
        --cluster-color-map <FILE> [--stats <FILE>]

=head2 DESCRIPTION

B<color_xgmml.pl> reads a SSN in the XGMML (XML) format and writes it to a new file after
adding cluster number and color attributes.

=head3 Arguments

=over

=item C<--ssn>

Path to the input SSN

=item C<--color-ssn>

Path to the output SSN

=item C<--cluster-map>

Path to a file that maps UniProt sequence ID to a cluster number

=item C<--cluster-num-map>

Path to a file that maps cluster number to sizes; the file is four columns
with the columns being seq-cluster-num, seq-cluster-size, node-cluster-num, node-cluster-size

=item C<--cluster-color-map>

Path to a file that maps cluster number based on sequence count to the color
as determined by the pipeline upstream

=item C<--stats>

Optional path to a file to write statistics (e.g. number of nodes, edges) to.

=back

=cut

