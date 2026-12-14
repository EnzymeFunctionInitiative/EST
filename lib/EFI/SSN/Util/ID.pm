
package EFI::SSN::Util::ID;

use strict;
use warnings;

use Cwd qw(abs_path);
use File::Basename qw(dirname);
use lib dirname(abs_path(__FILE__)) . "/../../..";

use EFI::Exception;
use EFI::ExitCodes qw(EX_NOINPUT EX_CANTCREAT);
use EFI::Sequence::Type qw(:types get_sequence_version);

use Exporter qw(import);


our @EXPORT_OK = qw(resolve_mapping parse_metanode_map_file save_cluster_map_file parse_cluster_map_file parse_singletons_file get_cluster_num_cols parse_cluster_num_map invert_cluster_map);




#
# get_cluster_num_cols
#
# Return the column numbers of the node and sequence cluster numbers
#
# Parameters:
#    $header - header line (tab separated)
#
# Returns:
#    two values (sequence col #, node col #)
#
sub get_cluster_num_cols {
    my $header = shift;

    # Empty file
    if (not $header) {
        return;
    }

    # Singletons
    my @ph = split(m/\t/, $header);
    if (@ph < 2) {
        return;
    }

    # Sequence - Cluster number (from sequences)
    if (@ph < 3) {
        return (1, 1);
    }

    if ($ph[1] =~ m/seq/) {
        return (1, 2);
    } else {
        return (2, 1);
    }
}


#
# save_cluster_map_file
#
# Save the given cluster ID->sequence ID mapping to a file.
#
# Parameters:
#    $clusterIdMap - hash ref containing map of cluster number to IDs in the cluster
#    $file - path to file to write mapping to
#
sub save_cluster_map_file {
    my $clusterIdMap = shift;
    my $file = shift;

    open my $fh, ">", $file or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to cluster map file '$file': $!",
    );

    $fh->print(join("\t", "node_label", "cluster_num_by_seq"), "\n");

    my @clusterIds = sort { $a <=> $b } keys %$clusterIdMap;

    foreach my $clusterId (@clusterIds) {
        foreach my $seqId (@{ $clusterIdMap->{$clusterId} }) {
            $fh->print(join("\t", $seqId, $clusterId), "\n");
        }
    }

    close $fh;
}


#
# parse_cluster_map_file
#
# Parse the file that maps cluster numbers to sequence IDs (or metanodes).
# Singletons (i.e. single column rows) are supported and are included in
# cluster 0.
#
# Parameters:
#    $file - file containing a map of cluster numbers to IDs (one-three columns, with header)
#    %opts - optional arguments (e.g. default_cluster_num)
#
# Returns:
#    hash ref mapping cluster number to IDs in cluster
#
sub parse_cluster_map_file {
    my $file = shift;
    my %opts = @_;

    my $defaultClusterNum = $opts{default_cluster_num} // 0;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open cluster map file '$file' for reading: $!",
    );

    my $header = <$fh>;
    return if not $header;
    my ($seqNumCol, $nodeNumCol) = get_cluster_num_cols($header);
    return if not $seqNumCol or not $nodeNumCol;

    # "node_label\tcluster_num_by_node\tcluster_num_by_seq
    my @header = split(m/\t/, $header);
    my $seqClusterToId = {};
    my $nodeClusterToId = {};

    while (my $line = <$fh>) {
        chomp $line;
        my @p = split(m/\t/, $line);
        my $seqNum = $p[$seqNumCol] || $defaultClusterNum;
        my $nodeNum = $p[$nodeNumCol] || $defaultClusterNum;
        push @{ $seqClusterToId->{$seqNum} }, $p[0];
        push @{ $nodeClusterToId->{$nodeNum} }, $p[0];
    }

    close $fh;

    return ($seqClusterToId, $nodeClusterToId);
}


#
# invert_cluster_map
#
# Convert a cluster-to-ID mapping into an ID-to-cluster mapping.
#
# Parameters:
#     $mapping - output from parse_cluster_map_file
#
# Returns:
#     hash ref
#
sub invert_cluster_map {
    my $clusterToIdMap = shift;

    my $clusterMap = {};

    foreach my $clusterNum (keys %$clusterToIdMap) {
        $clusterMap->{$_} = $clusterNum for @{ $clusterToIdMap->{$clusterNum} };
    }

    return $clusterMap;
}


#
# parse_singletons_file
#
# Parse the file that contains a list of singletons.  The file contains
# a header.
#
# Parameters:
#    $file - file containing a list of singletons.
#
# Returns:
#    array ref of IDs
#
sub parse_singletons_file {
    my $file = shift;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open singletons list file '$file' for reading: $!",
    );

    my $header = <$fh>;

    my @ids;
    while (my $line = <$fh>) {
        chomp $line;
        push @ids, $line;
    }

    close $fh;

    return \@ids;
}


#
# parse_metanode_map_file
#
# Parse the file that contains a mapping of metanodes (e.g. RepNodes or UniRef IDs) to IDs
#
# Parameters:
#    $file - file to read: if empty, then assume the input to the script is a UniProt cluster
#
# Returns:
#    type of input sequences: SEQ_UNIPROT, SEQ_UNIREF90, SEQ_UNIREF50; repnodes get converted to uniprot
#    mapping of metanode (sequence) IDs to UniProt IDs
#
sub parse_metanode_map_file {
    my $file = shift;

    if (not $file or not -f $file) {
        return SEQ_UNIPROT, {};
    }

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open metanode map file '$file' for reading: $!",
    );

    my $header = <$fh>;
    if (not $header) {
        return SEQ_UNIPROT, {};
    }

    # This file can have the following column cases:
    #     repnode_id   uniprot_id
    #     repnode_id   uniref90_id
    #     repnode_id   uniref50_id
    #     uniref90_id  uniprot_id
    #     uniref50_id  uniprot_id
    my ($metaCol, $seqTypeCol, $otherCol) = split(m/\t/, $header);

    # $type will be uniprot if it is a repnode network because it gets expanded
    my $type = SEQ_UNIPROT;
    my $ids = {};

    if ($metaCol =~ m/uniref(\d+)_id/) {
        $type = get_sequence_version("uniref$1");
    } elsif ($metaCol eq "repnode_id") {
        $type = SEQ_REPNODE;
    }

    while (my $line = <$fh>) {
        chomp $line;
        my ($metaId, @p) = split(m/\t/, $line);
        if ($p[1]) {
            push @{ $ids->{$metaId}->{$p[0]} }, $p[1];
        } else {
            push @{ $ids->{$metaId} }, $p[0];
        }
    }

    return $type, $ids;
}


sub resolve_mapping {
    my $clusterToId = shift;
    my $idType = shift;
    my $sourceIdMap = shift;

    return $clusterToId if not $idType or $idType eq SEQ_UNIPROT;

    my $newMap = {};

    foreach my $clusterNum (keys %$clusterToId) {
        foreach my $id (@{ $clusterToId->{$clusterNum} }) {
            # Get the list of UniProt IDs in this RepNode/UniRef ID cluster
            my $ids = $sourceIdMap->{$id} // [$id];
            # uniref ID -> repnode ID -> uniprot ID
            if (ref $ids eq "HASH") {
                foreach my $repnodeId (keys %$ids) {
                    push @{ $newMap->{$clusterNum} }, @{ $ids->{$repnodeId} };
                }
            # uniref ID or repnode ID -> uniprot ID
            } else {
                my @ids = @{ $ids };
                push @{ $newMap->{$clusterNum} }, @ids;
            }
        }
    }

    return $newMap;
}


#
# parse_cluster_num_map
#
# Parse the cluster number mapping output by the clustering script
#
# Parameters:
#    $file - path to file containing the table of sizes
#
# Returns:
#    $sizeBySequences - a hash ref mapping cluster number to the number of
#        sequences in the cluster (expanded metanodes)
#    $sizeByNodes - a hash ref mapping cluster number to the number of
#        nodes in the cluster (metanodes)
#
sub parse_cluster_num_map {
    my $file = shift;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read cluster map file '$file': $!",
    );

    my $headerLine = <$fh>;

    my $sizeBySequences = {};
    my $sizeByNodes = {};

    while (my $line = <$fh>) {
        chomp $line;
        my ($seqNum, $seqSize, $nodeNum, $nodeSize) = split(m/\t/, $line);
        $sizeBySequences->{$seqNum} = $seqSize;
        $sizeByNodes->{$nodeNum} = $nodeSize;
    }

    close $fh;

    return $sizeBySequences, $sizeByNodes;
}


1;
__END__

=head1 EFI::SSN::Util::ID

=head2 NAME

EFI::SSN::Util::ID - Perl module for parsing and performing various sequence ID-related actions.

=head2 SYNOPSIS

    use EFI::SSN::Util::ID qw(resolve_mapping parse_cluster_map_file save_cluster_map_file get_cluster_num_cols parse_metanode_map_file parse_cluster_num_map);

    # $clusterMapFile comes from another utility, the Python `compute_clusters.py` script
    my ($seqClusterToId, $nodeClusterToId) = parse_cluster_map_file($clusterMapFile);

    my $idToCluster = invert_cluster_map($nodeClusterToId);

    # Save the cluster ID -> sequence ID map to the specified file
    save_cluster_map_file($clusterIdMap, $clusterMapFile);

    # $metanodeMapFile comes from another utility, ssn_to_id_list.pl
    my ($idType, $sourceIdMap) = parse_metanode_map_file($metanodeMapFile);

    my $newClusterToId = resolve_mapping($seqClusterToId, $idType, $sourceIdMap);

    # $header = "node_label      cluster_num_by_seq      cluster_num_by_node"
    my ($seqNumCol, $nodeNumCol) = get_cluster_num_cols($header);

    # $clusterNumMapFile is typically output by compute_clusters.py
    my ($clusterSizesBySequences, $clusterSizesByNodes) = parse_cluster_num_map($clusterNumMapFile);

    my $ids = parse_singletons_file($singletonsFile);


=head2 DESCRIPTION

B<EFI::SSN::Util::ID> is a utility module that provides functions to parse and manipulate
files and structures that contain sequence ID information such as cluster number to IDs
and metanodes.  A metanode is a node in the network that represents one or more sequences.
For example, networks generated using UniRef will contain nodes that correspond to
UniRef sequences, which in turn represent one or more UniProt sequences.  Additionally,
metanodes can represent multiple sequences that are grouped together in RepNode networks
to reduce the size of the network.  Clusters can be numbered by sequence or by node;
by-sequence numbering takes into account all of the sequences in all of the metanodes
in the cluster (effectively expanding the metanode), whereas by-node numbering uses only
the metanodes in the cluster.  For UniProt networks metanodes are simply normal nodes
and by-sequence and by-node numbering is identical.


=head2 METHODS

=head3 C<parse_cluster_map_file($clusterMapFile)>

Parses a file that contains a mapping of sequence IDs to cluster numbers.  The file
is a tab-separated file with one to three columns, and includes a header.  For
example:

    node_label  cluster_num_by_seq cluster_num_by_node
    UNIPROT_ID  1                  1
    UNIPROT_ID2 1                  2
    UNIPROT_ID3 1                  1

=head4 Parameters

=over

=item C<$clusterMapFile>

A tab-separated file that with two or three columns; the first column being the
sequence ID, with the second and third columns being the cluster numbers (by sequence
and by node).  If there are only two columns then the cluster numbers are identical.

=item C<default_cluster_num>

Optional parameter, that if true, assigns the default cluster number (otherwise the
default cluster number will be zero if there is no cluster number specified in the file).

=back

=head4 Returns

=over

=item C<$seqClusterToId>

A hash ref that maps cluster numbers to an array of sequence IDs within that cluster.
The clusters that are returned are numbered by sequence (e.g. the C<cluster_num_seq>
column in the input file). For example, a RepNode network that contains cluster 1 with
a metanode C<"REPNODE_ID1"> that represents C<"UNIPROT_ID1"> and C<"UNIPROT_ID2">),
and cluster 2 with a metanode C<"REPNODE_ID2"> that represents C<"UNIPROT_ID3"> as
well as a single node C<"REPNODE_ID3"> would look like:

    {
        1 => ["UNIPROT_ID1", "UNIPROT_ID2", "REPNODE_ID1", ...],
        2 => ["UNIPROT_ID3", "REPNODE_ID2", "REPNODE_ID3", ...],
        ...
    }

=item C<$nodeClusterToId>

A hash ref that maps cluster numbers to an array of sequence IDs within that cluster.
The clusters that are returned are numbered by node/metanode (e.g. the
C<cluster_num_node> column in the input file).  In the example given above
(the C<$seqClusterToId> return value), the output would look like:

    {
        1 => ["REPNODE_ID1", ...],
        2 => ["REPNODE_ID2", "REPNODE_ID3", ...],
        ...
    }

=back
    
=head4 Example Usage

    my ($seqClusterToId, $nodeClusterToId) = parse_cluster_map_file($clusterMapFile);

    my ($seqClusterToId, $nodeClusterToId) = parse_cluster_map_file($clusterMapFile, default_cluster_num => 1);


=head3 C<invert_cluster_map($clusterMapping)>

Converts a cluster mapping structure output from C<parse_cluster_map_file> from a cluster-to-ID
mapping into a ID-cluster mapping.

=head4 Parameters

=over

=item C<$clusterMapping>

Hash ref output by C<invert_cluster_map>, containing a mapping of cluster number to list
of sequence IDs in the cluster

=back

=head4 Returns

Hash ref that maps every sequence ID to a cluster number, for example:

    {
        "UNIPROT_ID1" => 1,
        "UNIPROT_ID2" => 1,
        "UNIPROT_ID3" => 2,
        ...
    }

=head4 Example Usage

    my (undef, $nodeClusterToId) = parse_cluster_map_file($clusterMapFile);
    my $idClusterMap = invert_cluster_map($nodeClusterToId);


=head3 C<save_cluster_map_file($clusterIdMap, $clusterMapFile)>

Saves a cluster ID mapping to a tab-separated file containing two columns, containing
a mapping of sequence ID to cluster number.

=head4 Parameters

=over

=item C<$clusterIdMap>

A hash ref containing a mapping of cluster ID (number) to list (array ref) of sequence
IDs, e.g.

    {
        1 => ["UNIPROT_ID1", "UNIPROT_ID2", "REPNODE_ID1", ...],
        2 => ["UNIPROT_ID3", "REPNODE_ID2", "REPNODE_ID3", ...],
        ...
    }

=item C<$clusterMapFile>

A path to a file to write the mapping to.

=back

=head4 Example Usage

Given a hash ref that maps cluster numbers to an array of sequence IDs within that
cluster looking like the following:

    my $mapping = {
        1 => ["UNIPROT_ID1", "UNIPROT_ID2"],
        2 => ["UNIPROT_ID3"]
    };

    save_cluster_map_file($mapping, $outputFile);

This produces a file with the following contents:

    node_label  cluster_num_by_seq
    UNIPROT_ID  1
    UNIPROT_ID2 1
    UNIPROT_ID3 2


=head3 C<parse_singletons_file($singletonsFile)>

Parse a list of singletons in a file, with the format being a single column
file with a header:

    node_label
    UNIPROT_ID
    UNIPROT_ID2
    UNIPROT_ID3

=head4 Parameters

=over

=item C<$singletonsFile>

Path to a file containing IDs.

=back

=head4 Returns

An array ref of IDs.

=head4 Example Usage

    my $ids = parse_singletons($singletonsFile);
    foreach my $id (@$ids) {
        print "Singleton: $id\n";
    }


=head3 C<parse_metanode_map_file($metanodeMapFile)>

Parses a file that contains a mapping of metanodes to nodes within the metanode.
The result may be an empty hash ref in the case that the file is empty (which
occurs when the input to the pipeline is a UniProt network). Metanodes are
simply sequence IDs that represent multiple sequences. There may only be an
one-to-one mapping in which case the metanode represents itself (equivalent
to a UniProt ID). In the case that a RepNode network is based on a UniRef network,
the mapping returns a RepNode ID to a hash of lists, mapping RepNode to UniRef
ID to UniProt IDs in UniRef cluster.

=head4 Parameters

=over

=item C<$metanodeMapFile>

A tab-separated file with a header where the first column is the metanode
and the second column is the sequence within the metanode.

=back

=head4 Returns

=over

=item C<$idType>

One of C<SEQ_UNIREF90>, C<SEQ_UNIREF50>, C<SEQ_REPNODE>, or C<SEQ_UNIPROT>, indicating
the sequence type.

=item C<$sourceIdMap>

A hash ref that maps metanode to a list of sequences. For example:

    {
        "UNIPROT_ID1" => ["UNIPROT_ID1"],
        "METANODE_ID1" => ["UNIPROT_ID9", "UNIPROT_ID10", ...],
        "METANODE_ID2" => ["UNIPROT_ID20", "UNIPROT_ID30", ...],
        "METANODE_ID3" => ["UNIPROT_ID7"],
        ...
    }

If the input network is a RepNode network based on UniRef sequences, then the
result is more complicated:

    {
        "REPNODE_ID1" => {"UNIPROT_ID" => ["UNIPROT_ID1"]},
        "REPNODE_ID2" => {"METANODE_ID1" => ["UNIPROT_ID9", "UNIPROT_ID10", ...],
                          "METANODE_ID2" => ["UNIPROT_ID20", "UNIPROT_ID30", ...]},
        ...
    }

=back

=head4 Example Usage

    # $metanodeMapFile comes from another utility, ssn_to_id_list.pl
    my ($idType, $sourceIdMap) = parse_metanode_map_file($metanodeMapFile);
    use Data::Dumper;
    print "Source network type: $idType\n";
    print Dumper($sourceIdMap);


=head3 C<resolve_mapping($clusterToId, $idType, $sourceIdMap)>

Expands any metanode IDs in the C<$clusterToId> data structure to the full set of sequences.
For example, if cluster 1 contains 5 metanodes, with each one containing 3 sequences, the
structure returned will have cluster 1 with 15 sequences rather than the 5 metanodes.

A metanode is a node that represents other nodes, i.e. RepNodes (representative nodes that
cluster together sequences based on some percent identity) and UniRef IDs (which cluster
sequences together based on sequence similarity).  Metanodes take the same format as
sequence IDs since they are actually a sequence ID that represents other sequences.

=head4 Parameters

=over

=item C<$clusterToId>

A hash ref that maps cluster number to lists of sequence IDs (which may be metanodes).

    {
        1 => ["UNIPROT_ID1", "UNIPROT_ID2", "METANODE_ID1", ...],
        2 => ["UNIPROT_ID3", "METANODE_ID2", "METANODE_ID3", ...],
        ...
    }

=item C<$idType>

A string that specifies the type of IDs in the C<$sourceIdMap> parameter.  It can be
C<SEQ_UNIREF90>, C<SEQ_UNIREF50>, C<SEQ_REPNODE>, and C<SEQ_UNIPROT>.  If it is empty
or undefined, the input is assumed to be UniProt sequences and the output of the
function will be the same as the input C<$clusterToId>.  The constants are available
in B<EFI::Sequence::Type>.

=item C<$sourceIdMap>

A hash ref that maps metanode IDs to sequence IDs in the metanode.  If this is empty or
undefined, the input is assumed to be UniProt sequences and the output of the function
will be the same as the input C<$clusterToId>.  If an ID in C<$clusterToId> is not
present in the mapping then that ID is assumed to be a UniProt ID.

    {
        "UNIPROT_ID1" => ["UNIPROT_ID1"],
        "METANODE_ID1" => ["UNIPROT_ID9", "UNIPROT_ID10", ...],
        "METANODE_ID2" => ["UNIPROT_ID20", "UNIPROT_ID30", ...],
        "METANODE_ID3" => ["UNIPROT_ID7"],
        ...
    }

=back

=head4 Returns

Returns a hash ref that maps cluster number to the full list of IDs (expanded from
the metanode).

    {
        1 => ["UNIPROT_ID1", "UNIPROT_ID9", "UNIPROT_ID10", ...],
        2 => ["UNIPROT_ID3", "UNIPROT_ID20", "UNIPROT_ID30", ...],
        ...
    }

=head4 Example Usage

    my $clusterToId = {}; # get the mapping somehow
    my $sourceIdMap = {}; # get the mapping somehow
    my $newMapping = resolve_mapping($clusterToId, SEQ_REPNODE, $sourceIdMap);

    foreach my $clusterNum (keys %$newMapping) {
        foreach my $id (@{ $newMapping->{$clusterNum} }) {
            print "$clusterNum\t$id\n";
        }
    }


=head3 C<get_cluster_num_cols($header)>

Returns the column index of the cluster number by sequence and by node in
C<cluster_id_map> files. These are used when parsing rows in the file to
extract the sequence cluster number.

=head4 Parameters

A tab-separated 2-3 column header line.  For example:

    # $header = "node_label      cluster_num_by_seq      cluster_num_by_node"

=head4 Returns

=over

=item $seqNumCol

The column index of the clusters numbered by sequence.

=item $nodeNumCol

The column index of the clusters numbered by nodes.

=back

=head4 Example Usage

    my ($seqNumCol, $nodeNumCol) = get_cluster_num_cols($header);
    chomp(my $row = getLine());
    my @p = split(m/\t/, $row);
    my $clusterNum = $p[$seqNumCol];




=head3 C<parse_cluster_num_map($file)>

Parse the cluster number mapping file that is output by B<compute_clusters.py>
as part of the color SSN workflow.  The file a tab-separated file with a header
giving the value in the columns, typically looking as follows:

    cluster_num_by_seq cluster_size_by_seq cluster_num_by_node cluster_size_by_node
    1                  19                  1                   12
    2                  12                  3                   7
    3                  7                   2                   11

For inputs that are UniProt the values will always be the same.

=head4 Parameters

=over

=item C<$file>

Path to the cluster num mapping file.

=back

=head4 Returns

Two hash refs mapping the cluster numbers to sizes:

=over

=item C<$clusterSizesBySequences>

The number of sequences in each cluster (including any sequences in the metanodes).

=item C<$clusterSizesByNodes>

The number of sequences in each cluster (metanodes only).

=back

=head4 Example Usage

    # $clusterNumMapFile contains the data specified above
    my ($clusterSizesBySequences, $clusterSizesByNodes) = parse_cluster_num_map($clusterNumMapFile);

    # $clusterSizesBySequences contains: 
    #     {
    #         1 => 19,
    #         2 => 12,
    #         3 => 7
    #     }

    # $clusterSizesByNodes contains:
    #     {
    #         1 => 12,
    #         2 => 11,
    #         3 => 7
    #     }


=cut

