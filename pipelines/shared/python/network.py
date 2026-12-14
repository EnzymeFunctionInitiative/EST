import os
import sys

import igraph

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFIIOError,
    EFIInputDataError,
    EFINoInputError,
    ExitCode,
)


class SsnNetworkGraph:
    """
    Utility class for working with the SSN network graph (the mathematical graph, not visual) and edgelist.
    An edgelist is an array of length N, where each element of the array is another array of size two.
    The second array corresponds to the node indices of an edge.
    The node indices have been numbered in the order in which they occur in the file, starting at zero.
    """

    def __init__(self, idx_label_map, idx_size_map, max_node_idx):
        """
        Create an object

        Parameters
        ----------
            idx_label_map
                a map of node indices to node labels (e.g. sequence IDs)
            idx_size_map
                a map of node indices to node size (e.g. UniRef/repnode)
            max_node_idx
                the maximum node index that will be encountered; this is used to handle any
                singletons that occur after the last numbered cluster
        """
        self.idx_label_map = idx_label_map
        self.idx_size_map = idx_size_map
        self.max_node_idx = max_node_idx
        self.G = None

    def load_from_edgelist(self, edgelist_file: str):
        """
        Load the edgelist into an igraph Graph

        Parameters
        ----------
            edgelist_file
                path to a file containing the edgelist
        """
        if not os.path.isfile(edgelist_file):
            raise EFINoInputError(f"Edgelist file '{edgelist_file}' does not exist")
        try:
            self.G = igraph.Graph.Read_Edgelist(edgelist_file, directed=False)
        except OSError as e:
            raise EFIIOError(f"Unable to read edgelist file '{edgelist_file}': {e}") from e
        except Exception as e:
            raise EFIDataError(f"Malformed edgelist file '{edgelist_file}': {e}") from e

        # Add any singletons that are numbered after the last cluster in the edgelist
        current_vertex_count = self.G.vcount()

        if self.max_node_idx >= current_vertex_count:
            self.G.add_vertices( (self.max_node_idx + 1) - current_vertex_count )

    def compute_clusters(self):
        """
        Compute the clusters in the network; these are weakly-connected components as determined by igraph
        """
        # Use igraph to cluster the nodes
        self.components = self.G.connected_components(mode="weak")

        # Calculate the cluster sizes by two different metrics (number of nodes and number of sequences)
        self.cluster_size_by_node, self.cluster_size_by_seq, self.singletons = self.compute_cluster_sizes()

        # Sort by cluster node size and then assign a cluster number to each node, with the numbering
        # done according to the number of nodes in the cluster
        self.cluster_num_by_node, self.cluster_num_map_by_node = self.compute_cluster_numbers(self.cluster_size_by_node)

        # Sort by cluster sequence size and then assign a cluster number to each node, with the numbering
        # done according to the number of sequences in the cluster (e.g. accounting for UniRef/repnodes)
        self.cluster_num_by_seq, self.cluster_num_map_by_seq = self.compute_cluster_numbers(self.cluster_size_by_seq)

    def compute_cluster_sizes(self) -> tuple[dict, dict, dict]:
        """
        Compute the sizes of the clusters in network by number of nodes and number of sequences

        Returns
        -------
            dict of cluster size by number of nodes in the cluster
            dict of cluster size by number of sequences in the cluster
            dict of singletons (node index -> sequence ID)
        """
        # This is a mapping of node index to cluster sizes computed by number of nodes in the cluster
        cluster_size_by_node = {}
        # This is a mapping of node index to cluster sizes computed by number of sequences in the cluster
        cluster_size_by_seq = {}
        # Map of singletons (i.e. nodes that have one sequence in them)
        singletons = {}

        # Loop over every cluster (e.g. component) and assign cluster numbers to the nodes (by number of nodes in cluster)
        for cluster_idx, comp_list in enumerate(self.components):
            # Find the expanded (e.g. UniRef/repnodes) size of the cluster
            size_by_seq = 0
            for node_idx in comp_list:
                # Save the info for the size of the cluster by number of sequences
                num_seqs_in_node = self.idx_size_map.get(node_idx, 1)
                size_by_seq += num_seqs_in_node
            size_by_node = len(comp_list)
            # Save the expanded size (e.g. accounting for UniRef/repnodes) of the cluster
            if size_by_seq <= 1:
                node_idx = comp_list[0]
                if node_idx not in self.idx_label_map:
                    raise EFIInputDataError(
                        f"Node index {node_idx} in SSN edgelist is missing from node label map",
                        code=ExitCode.EX_EFI_INVALID_SSN,
                    )
                singletons[node_idx] = self.idx_label_map[node_idx]
            else:
                cluster_size_by_seq[cluster_idx] = size_by_seq
                cluster_size_by_node[cluster_idx] = size_by_node

        return cluster_size_by_node, cluster_size_by_seq, singletons

    def compute_cluster_numbers(self, cluster_sizes: dict) -> tuple[dict, dict]:
        """
        Create cluster numbers based on the sizes in the input dict

        Parameters
        ----------
            cluster_sizes
                mapping of cluster index (from self.components) to size (either number
                of sequences of number of nodes)

        Returns
        -------
            dict mapping node index to cluster number
            dict mapping original cluster number to computed cluster number
        """
        # Order by cluster size
        cluster_size_order = dict(sorted(cluster_sizes.items(), key=lambda item: item[1], reverse=True))
        new_cluster_num = 0
        idx_cluster = {}
        cluster_num_map = {}  # Map the old numbering (e.g. index into self.components) to the new numbering
        # Assign numbers; idx is the old cluster (self.components) index, but the dict is sorted based on the value (cluster size)
        for idx in cluster_size_order:
            is_singleton = False
            for node_idx in self.components[idx]:
                if node_idx not in self.singletons:
                    idx_cluster[node_idx] = new_cluster_num + 1
                else:
                    is_singleton = True
            if not is_singleton:
                cluster_num_map[idx] = new_cluster_num + 1
                new_cluster_num += 1
        return idx_cluster, cluster_num_map

    def save_cluster_info(self, info_file: str):
        """
        Save the cluster size information to a file, formatted as
        "cluster_num_by_seq\tcluster_size_by_seq\tcluster_num_by_node\tcluster_size_by_node"

        Parameters
        ----------
            info_file
                path to a file to output cluster info to
        """
        try:
            with open(info_file, "w") as fh:
                fh.write("cluster_num_by_seq\tcluster_size_by_seq\tcluster_num_by_node\tcluster_size_by_node\n")
                # The dict idx here represents the old (self.components) cluster number; sorting
                # in the file will be done by sequence number
                for idx in self.cluster_num_map_by_seq:
                    cluster_num_seq = self.cluster_num_map_by_seq[idx]
                    cluster_num_node = self.cluster_num_map_by_node[idx]
                    cluster_size_seq = self.cluster_size_by_seq[idx]
                    cluster_size_node = self.cluster_size_by_node[idx]
                    fh.write(f"{cluster_num_seq}\t{cluster_size_seq}\t{cluster_num_node}\t{cluster_size_node}\n")
        except OSError as e:
            raise EFICantCreatError(f"Unable to write cluster info file '{info_file}': {e}") from e

    def save_singletons(self, singletons_file: str):
        """
        Save the list of singletons to a file, formatted as a single column with a header

        Parameters
        ----------
            singletons_file
                path to a file to output singleton list to
        """
        try:
            with open(singletons_file, "w") as fh:
                fh.write("node_label\n")
                ids = list(self.singletons.values())
                ids.sort()
                for id in ids:
                    fh.write(f"{id}\n")
        except OSError as e:
            raise EFICantCreatError(f"Unable to write singletons file '{singletons_file}': {e}") from e

    def save_clusters(self, cluster_file: str):
        """
        Save the cluster connectivity (connected components) to a file, formatted as
        "node_label\tcluster_num_by_seq\tcluster_num_by_node"

        Parameters
        ----------
            cluster_file
                path to a file to output cluster connectivity to
        """
        try:
            with open(cluster_file, "w") as fh:
                fh.write("node_label\tcluster_num_by_seq\tcluster_num_by_node\n")
                # Write the file in order of sequence cluster number
                for idx in self.cluster_num_map_by_seq:
                    comp_list = self.components[idx]
                    for node_idx in comp_list:
                        if node_idx not in self.singletons:
                            label_id = self.idx_label_map.get(node_idx, "")
                            cnum_node = self.cluster_num_by_node[node_idx]
                            cnum_seq = self.cluster_num_by_seq[node_idx]
                            fh.write(f"{label_id}\t{cnum_seq}\t{cnum_node}\n")
        except OSError as e:
            raise EFICantCreatError(f"Unable to write cluster file '{cluster_file}': {e}") from e

