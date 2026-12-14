"""
Download data file from a remote server. The data file can be complete or can be split
into multiple pieces using the 'split' Unix command, and this state is taken into
account when processing the downloaded file.
"""

import argparse
import collections
import hashlib
import io
import os
import pathlib
import socket
import sys
import urllib.error
import urllib.request

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFIIOError,
    EFINoInputError,
    EFITempFailError,
    run_cli,
)

BLOCK_SIZE = 8192


def parse_args() -> argparse.Namespace:
    """
    Parse the command line arguments and return a data structure with argument data.

    Returns
    -------
        argparse.Namespace object holding attributes corresponding to arguments
    """

    parser = argparse.ArgumentParser(description="Download data file for EFI KBase app")
    parser.add_argument("--remote-dir", required=True, type=str, help="URL of the directory in which the file resides")
    parser.add_argument("--remote-file", required=True, type=str, help="Name of the file on the remote to download")
    parser.add_argument("--local-dir", required=True, type=str, help="Path to local directory where file will be unpacked")
    parser.add_argument("--local-file", required=True, type=str, help="Path to file on local system where download file is placed")
    args = parser.parse_args()
    return args


def get_remote_file_contents(remote_file_url: str, *, allow_not_found: bool = True):
    """
    Download the file as a string and return file contents to user.

    Parameters
    ----------
        remote_file_url
            complete URL for a file
        allow_not_found
            if True, return None on HTTP 404; otherwise raise EFINoInputError

    Returns
    -------
        StringIO containing file contents if successful retrieval; None if HTTP 404 and allow_not_found is True
    """

    try:
        response = urllib.request.urlopen(remote_file_url)
    except urllib.error.HTTPError as e:
        if e.code == 404 and allow_not_found:
            return None
        if e.code >= 500 or e.code == 429:
            raise EFITempFailError(f"Transient HTTP {e.code} error fetching '{remote_file_url}': {e}") from e
        raise EFINoInputError(f"HTTP {e.code} error fetching '{remote_file_url}': {e}") from e
    except (urllib.error.URLError, TimeoutError, socket.timeout) as e:
        raise EFITempFailError(f"Network error fetching '{remote_file_url}': {e}") from e

    try:
        file_contents = response.read()
    except (OSError, TimeoutError, socket.timeout) as e:
        raise EFITempFailError(f"Error reading response from '{remote_file_url}': {e}") from e

    try:
        return io.StringIO(file_contents.decode('utf-8'))
    except UnicodeDecodeError as e:
        raise EFIDataError(f"Remote file '{remote_file_url}' is not valid UTF-8: {e}") from e


def get_file_list(remote_dir_url: str, remote_file: str) -> dict | None:
    """
    Retrieve a list of files created by 'split' on the remote that need to be fetched.
    If a file 'remote_dir_url/remote_file.file_list' is present on the server, that means
    that the file has been split and a list of the split files is returned.  If there
    is no file ending in '.file_list' then None is returned.  '.file_list'
    is assumed to be the output of the 'md5sum' program used to generate hashes for
    verification of file integrity.

    Parameters
    ----------
        remote_dir_url
            URL of directory on remote that contains files
        remote_file
            name of the file on the remote to download

    Returns
    -------
        dictionary of files to checksum (MD5) for each file on the remote, or None if not split
    """

    remote_file_url = remote_dir_url + "/" + remote_file + ".file_list"

    remote_listing = get_remote_file_contents(remote_file_url, allow_not_found=True)
    if remote_listing is None:
        return None

    files = collections.OrderedDict()
    for line_no, raw_line in enumerate(remote_listing, start=1):
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(" *", 1)
        if len(parts) != 2 or not parts[0] or not parts[1]:
            raise EFIDataError(
                f"Malformed entry at line {line_no} of '{remote_file_url}': expected '<md5> *<filename>'"
            )
        files[parts[1]] = parts[0]

    if not files:
        raise EFIDataError(f"Remote file list '{remote_file_url}' is empty")

    return files


def get_remote_checksum(remote_dir_url: str, remote_file: str) -> str | None:
    """
    Return the MD5 hash from the MD5 file corresponding to the remote file (not split).

    Parameters
    ----------
        remote_dir_url
            URL of directory on remote that contains files
        remote_file
            name of the file on the remote to download

    Returns
    -------
        MD5 hash of the remote file as provided by the remote
    """

    remote_file_url = remote_dir_url + "/" + remote_file + ".md5"

    checksum_data = get_remote_file_contents(remote_file_url, allow_not_found=True)
    if checksum_data is None:
        return None

    parts = checksum_data.read().strip().split()
    if parts and parts[0]:
        return parts[0]
    return None


def download_file(url: str, dest_file) -> None:
    """
    Download a file from the remote and save it to the specified local file.

    Parameters
    ----------
        url
            URL of the remote file
        dest_file
            local path to store downloaded file to
    """

    try:
        u = urllib.request.urlopen(url)
    except urllib.error.HTTPError as e:
        if e.code >= 500 or e.code == 429:
            raise EFITempFailError(f"Transient HTTP {e.code} error downloading '{url}': {e}") from e
        raise EFINoInputError(f"HTTP {e.code} error downloading '{url}': {e}") from e
    except (urllib.error.URLError, TimeoutError, socket.timeout) as e:
        raise EFITempFailError(f"Network error downloading '{url}': {e}") from e

    try:
        with open(dest_file, "wb") as f:
            chunk = u.read(BLOCK_SIZE)
            while chunk:
                f.write(chunk)
                chunk = u.read(BLOCK_SIZE)
    except (TimeoutError, socket.timeout) as e:
        raise EFITempFailError(f"Network timeout while downloading '{url}': {e}") from e
    except OSError as e:
        raise EFICantCreatError(f"Unable to write downloaded file '{dest_file}': {e}") from e


def calculate_md5(file_path) -> str:
    """
    Calculate the MD5 hash for the file specified by the path.

    Parameters
    ----------
        file_path
            path to a file on the local file system

    Returns
    -------
        MD5 hash of the file
    """

    hash_md5 = hashlib.md5()
    try:
        with open(file_path, "rb") as fh:
            chunk = fh.read(BLOCK_SIZE)
            while chunk:
                hash_md5.update(chunk)
                chunk = fh.read(BLOCK_SIZE)
    except OSError as e:
        raise EFIIOError(f"Unable to read '{file_path}' for MD5 checksum: {e}") from e
    return hash_md5.hexdigest()


def compare_md5(remote_md5: str, local_md5: str) -> bool:
    """
    Compare two checksums.

    Parameters
    ----------
        remote_md5
            hash computed remotely of the remote file by md5sum
        local_md5
            hash computed locally of local file by md5sum

    Returns
    -------
        True if the MD5s are equal, False otherwise
    """

    if remote_md5 != local_md5:
        print(f"Remote MD5 {remote_md5} doesn't match local MD5 {local_md5}", file=sys.stderr)
        return False
    return True


@run_cli
def main():
    args = parse_args()

    # Check if the remote file is actually a collection of files that were split up
    file_list = get_file_list(args.remote_dir, args.remote_file)

    # If the remote was split, then download all of the split files
    if file_list is not None:
        local_dir = pathlib.Path(args.local_dir)
        try:
            local_dir.mkdir(parents=True, exist_ok=True)
        except OSError as e:
            raise EFICantCreatError(f"Unable to create local directory '{local_dir}': {e}") from e

        temp_files = []
        for fname in file_list.keys():
            temp_local_file = local_dir / fname
            temp_files.append(temp_local_file)
            remote_url = args.remote_dir + "/" + fname

            print(f"Downloading {remote_url}")
            download_file(remote_url, temp_local_file)

            local_md5 = calculate_md5(temp_local_file)
            if not compare_md5(file_list[fname], local_md5):
                raise EFIDataError(
                    f"File '{fname}' was not downloaded correctly from '{remote_url}'; MD5 checksums do not match"
                )

        # Concatenate all of the files that were downloaded into one file
        try:
            with open(args.local_file, "wb") as merged:
                for fname in temp_files:
                    with open(fname, "rb") as fh:
                        chunk = fh.read(BLOCK_SIZE)
                        while chunk:
                            merged.write(chunk)
                            chunk = fh.read(BLOCK_SIZE)
        except OSError as e:
            raise EFICantCreatError(f"Unable to write merged file '{args.local_file}': {e}") from e

    else:
        remote_url = args.remote_dir + "/" + args.remote_file

        print(f"Downloading {remote_url}")
        download_file(remote_url, args.local_file)

        remote_md5 = get_remote_checksum(args.remote_dir, args.remote_file)
        if remote_md5 is None:
            raise EFINoInputError(
                f"Checksum file for '{args.local_file}' could not be retrieved from '{remote_url}.md5'"
            )

        local_md5 = calculate_md5(args.local_file)
        if not compare_md5(remote_md5, local_md5):
            raise EFIDataError(
                f"File '{args.local_file}' was not downloaded correctly from '{remote_url}'; MD5 checksums do not match"
            )


if __name__ == '__main__':
    main()


