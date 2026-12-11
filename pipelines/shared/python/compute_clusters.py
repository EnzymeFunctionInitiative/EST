import argparse
import os
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from network import SsnNetworkGraph
from pyEFI.exit_codes import EFIDataError, EFIIOError, EFINoInputError, run_cli


def add_args(parser: argparse.ArgumentParser):
    """
    add arguments ``parser`` for computing clusters
    """
    parser.add_argument("--edgelist", required=True, type=str, help="The edgelist file to compute on")
    parser.add_argument("--index-seqid-map", required=True, type=str, help="The file containing a mapping of edgelist node indices (col 1) to node sequence ID (col 2) and node size (col 3; for UniRef/repnode)")
    parser.add_argument("--clusters", required=True, type=str, help="The output file to store node sequence ID (col 1) to cluster num (col 2 by seq, col 3 by seq)")
    parser.add_argument("--singletons", required=True, type=str, help="The output file to store singletons (clusters with only one sequence) in")
    parser.add_argument("--cluster-num-map", required=True, type=str, help="path to an output file containing a mapping of cluster number based on sequences to number based on nodes")


def check_args(args: argparse.Namespace) -> argparse.Namespace:
    """
    Test file paths and rewrite them to be absolute
    """
    if not os.path.exists(args.edgelist):
        raise EFINoInputError(f"Edgelist file '{args.edgelist}' does not exist")

    if not os.path.exists(args.index_seqid_map):
        raise EFINoInputError(f"Index-sequence ID mapping file '{args.index_seqid_map}' does not exist")

    args.edgelist = os.path.abspath(args.edgelist)
    args.index_seqid_map = os.path.abspath(args.index_seqid_map)
    args.clusters = os.path.abspath(args.clusters)
    args.singletons = os.path.abspath(args.singletons)
    args.cluster_num_map = os.path.abspath(args.cluster_num_map)

    return args


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Compute clusters from a SSN edgelist")
    add_args(parser)
    return parser


def get_node_id_mapping(id_map_file: str) -> tuple[dict, dict, int]:
    """
    Load a file that maps node index to sequence ID and sequence metanode size
    (e.g. the file has node_idx, seq_id, seq_size for column names). If the
    input network is UniProt (i.e. not UniRef or RepNode) then the size column
    will always be zero.

    Parameters
    ----------
        id_map_file
            path to the file that contains the mapping

    Returns
    -------
        dict mapping node index to sequence ID
        dict mapping node index to metanode size
        maximum node index value
    """

    idx_seqid_map = {}
    idx_node_size = {}

    max_index = -1

    try:
        with open(id_map_file) as fh:
            header = fh.readline()
            for line_no, line in enumerate(fh, start=2):
                parts = line.rstrip().split("\t")
                if len(parts) >= 2:
                    try:
                        idx = int(parts[0])
                        size = int(parts[2]) if len(parts) >= 3 else 0
                    except ValueError as e:
                        raise EFIDataError(
                            f"Invalid numeric field in '{id_map_file}' at line {line_no}: {e}"
                        ) from e
                    idx_seqid_map[idx] = parts[1]
                    idx_node_size[idx] = size if size > 0 else 1
                    max_index = max(max_index, idx)
    except FileNotFoundError as e:
        raise EFINoInputError(f"Index-sequence ID mapping file '{id_map_file}' does not exist") from e
    except OSError as e:
        raise EFIIOError(f"Unable to read '{id_map_file}': {e}") from e

    return idx_seqid_map, idx_node_size, max_index


@run_cli
def main():
    args = check_args(create_parser().parse_args())

    idx_seqid_map, idx_size_map, max_node_idx = get_node_id_mapping(args.index_seqid_map)

    net_graph = SsnNetworkGraph(idx_seqid_map, idx_size_map, max_node_idx)
    net_graph.load_from_edgelist(args.edgelist)
    net_graph.compute_clusters()
    net_graph.save_clusters(args.clusters)
    net_graph.save_cluster_info(args.cluster_num_map)
    net_graph.save_singletons(args.singletons)


if __name__ == "__main__":
    main()




