#!/usr/bin/env python

"""
merge_shortbred.py
==================
Please type "./merge_shortbred.py -h" for usage help

Authors:
  Eric A. Franzosa (franzosa@hsph.harvard.edu)

Copyright (c) 2016 Harvard T. H. Chan School of Public Health

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
"""

from __future__ import print_function # PYTHON 2.7+ REQUIRED
import argparse
import csv
import os
import re
import sys

_PYEFI_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "lib", "pyEFI"))
if os.path.isdir(_PYEFI_DIR) and _PYEFI_DIR not in sys.path:
    sys.path.insert(0, _PYEFI_DIR)

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFIIOError,
    EFINoInputError,
    run_cli,
)

#-------------------------------------------------------------------------------
# description
#-------------------------------------------------------------------------------

description = """
DESCRIPTION:

  This is a python program for integrating ShortBRED output with 
  a sequence similarity network. It is a component of the 
  Chemically-Guided Functional Profiling workflow described in:

  <citation>

BASIC OPERATION:

  ./merge_shortbred.py sample1.txt sample2.txt ... sampleN.txt --clusters-file cgfp-clusters.txt

ARGUMENTS:
"""

#-------------------------------------------------------------------------------
# constants
#-------------------------------------------------------------------------------

c_na = "#N/A"
c_epsilon = 1e-20
c_default_genome_size = 5e6
c_delim = "|"

#-------------------------------------------------------------------------------
# arguments
#-------------------------------------------------------------------------------

def get_args( ):
    """ master argument parser """
    parser = argparse.ArgumentParser( 
        description=description, 
        formatter_class=argparse.RawTextHelpFormatter,
    )
    parser.add_argument( 
        "shortbred_outputs",
        type=str,
        metavar="<path(s) to shortbred outputs>",
        nargs="+",
        help="One or more output files from ShortBRED quantify",
    )
    parser.add_argument( 
        "-c", "--clusters-file",
        required=True,
        metavar="<path>",
        type=str,
        help="Clusters file created from parse_ssn.py",
    )
    parser.add_argument( 
        "-p", "--protein-abundance-file",
        type=str,
        metavar="<path>",
        default="protein-abundance.txt",
        help="Path to output file 1: abundance of individual proteins",
    )
    parser.add_argument( 
        "-C", "--cluster-abundance-file",
        type=str,
        metavar="<path>",
        default="cluster-abundance.txt",
        help="Path to output file 2: abundance of SSN clusters",
    )
    parser.add_argument( 
        "-n", "--sum-normalize",
        action="store_true",
        help="Sum-normalize the output files (force columns sums = 1.0)",
    )
    parser.add_argument( 
        "-g", "--genome-size-normalize",
        type=str,
        default=None,
        metavar="<path>",
        help="Perform genome-size normalization (requires mapping from sample ID to average genome size)",
    )
    args = parser.parse_args()
    return args

#-------------------------------------------------------------------------------
# utilities and file i/o
#-------------------------------------------------------------------------------

def try_open( path, mode="r", *args ):
    """ open and fail with structured EFIError """
    is_write = any(m in mode for m in ("w", "a", "x", "+"))
    try:
        return open( path, mode, *args )
    except FileNotFoundError as e:
        if is_write:
            raise EFICantCreatError( f"Unable to create output file '{path}': {e}" ) from e
        raise EFINoInputError( f"Unable to open input file '{path}': file not found" ) from e
    except OSError as e:
        if is_write:
            raise EFICantCreatError( f"Unable to write output file '{path}': {e}" ) from e
        raise EFIIOError( f"Unable to open '{path}': {e}" ) from e

def read_lines( fh, headers=True, dialect="excel" ):
    for row in csv.reader( fh, dialect=dialect ):
        if headers:
            headers=False
        else:
            yield row

def read_dict( fh, kdex=0, vdex=1, multivalue=False,
               headers=False, func=None, dialect="excel" ):
    d = {}
    path_name = getattr( fh, "name", "<stream>" )
    for line_no, row in enumerate( read_lines( fh, headers=headers, dialect=dialect ), start=1 ):
        if not row:
            continue
        try:
            key = row[kdex]
            val = row[vdex]
            val = val if func is None else func( val )
        except (IndexError, ValueError) as e:
            raise EFIDataError( f"Malformed row {line_no} in '{path_name}': {e}" ) from e
        if not multivalue:
            d[key] = val
        else:
            d.setdefault( key, [] ).append( val )
    return d

def strat_sort( k ):
    key = k.split( c_delim )
    try:
        if key[0] == c_na:
            key[0] = 0
        elif "S" not in key[0]:
            key[0] = int( key[0] )
        else:
            key[0] = int( key[0][1:] ) + 1e9 # hack to put singletons at the end
    except ValueError as e:
        raise EFIDataError( f"Invalid cluster key '{k}' in ShortBRED merge: {e}" ) from e
    return key

def write_nested_dict( dd, path, missing=0 ):
    colheads = sorted( dd )
    rowheads = set( )
    for c, cdict in dd.items( ):
        rowheads.update( cdict )
    rowheads = sorted( rowheads, key=lambda x: strat_sort( x ) )
    try:
        with try_open( path, "w" ) as fh:
            print( "\t".join( [r"Feature \ Sample"] + colheads ), file=fh )
            for r in rowheads:
                outline = []
                for c in colheads:
                    outline.append( dd[c].get( r, missing ) )
                outline = [r] + ["%.6g" % k for k in outline]
                print( "\t".join( outline ), file=fh )
    except OSError as e:
        raise EFICantCreatError( f"Unable to write output file '{path}': {e}" ) from e

def clean_acc( acc ):
    if re.search( r"^(>)?[a-z]{2}\|", acc ):
        acc = acc.split( c_delim )[1]
    return acc

#-------------------------------------------------------------------------------
# main
#-------------------------------------------------------------------------------

@run_cli
def main( ):
    args = get_args()
    # load cluster mapping
    with try_open( args.clusters_file ) as fh:
        cmap = read_dict( fh, kdex=1, vdex=0, dialect="excel-tab" )
    # load shortbred outputs
    dd = {}
    for p in args.shortbred_outputs:
        name = os.path.split( p )[1].split( "." )[0]
        with try_open( p ) as fh:
            sdict = read_dict( fh, headers=True,
                               func=float, dialect="excel-tab" )
        # rebuild dict with clean acc
        sdict = {clean_acc( k ): v for k, v in sdict.items( )}
        # update keys with cluster numbers
        sdict = {c_delim.join( [cmap.get( k, c_na ), k] ): v for k, v in sdict.items( )}
        dd[name] = sdict
    # genome-size-normalize?
    if args.genome_size_normalize is not None:
        with try_open( args.genome_size_normalize ) as fh:
            sizes = read_dict( fh, func=float, dialect="excel-tab" )
        for name, sdict in dd.items( ):
            if name in sizes:
                ags = sizes[name]
            else:
                ags = c_default_genome_size
                print( "Missing genome size information for sample:",
                       name, file=sys.stderr )
            # approximation for CPG normalization from RPKM (v) units
            dd[name] = {k: v * ags * 1e-9 for k, v in sdict.items( )}
    # sum-normalize?
    if args.sum_normalize:
        for name, sdict in dd.items( ):
            total = sum( sdict.values( ) )
            if total > 0.0:
                dd[name] = {k: v / total for k, v in sdict.items( )}
            else:
                dd[name] = {k: 0 for k, v in sdict.items( )}
    # write out the proteins file
    write_nested_dict( dd, args.protein_abundance_file )
    # collapse proteins to clusters
    for name, sdict in dd.items( ):
        cdict = {}
        for k, v in sdict.items( ):
            parts = k.split( c_delim, 1 )
            if len( parts ) != 2:
                raise EFIDataError( f"Malformed stratified key '{k}'" )
            cluster, _protein = parts
            cdict[cluster] = cdict.get( cluster, 0 ) + v
        dd[name] = cdict
    # write out the clusters file
    write_nested_dict( dd, args.cluster_abundance_file )
            
if __name__ == "__main__":
    main( )
