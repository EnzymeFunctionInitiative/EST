#!/usr/bin/env perl

use strict;
use warnings;

use Capture::Tiny qw(:all);
use File::Copy;
use File::Find;
use File::Path qw(rmtree);
use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(
    EX_OK
    EX_USAGE
    EX_DATAERR
    EX_NOINPUT
    EX_UNAVAILABLE
    EX_CANTCREAT
    EX_IOERR
    EX_EFI_INVALID_SSN
);
use EFI::Options;


run_cli(sub {
    # Exits if help is requested or errors are encountered
    my $opts = validateAndProcessOptions();

    my $invalidCode = (lc($opts->{out_ext}) eq "xgmml") ? EX_EFI_INVALID_SSN : EX_DATAERR;

    if (not isZip($opts->{in})) {
        EFI::Exception->throw(
            code    => $invalidCode,
            message => "Invalid file type for '$opts->{in}': not a valid ZIP archive",
        );
    }

    # Extract the entire zip file to a temporary directory
    my $tempDir = "$opts->{out}.tempunzip";

    mkdir $tempDir or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to create temporary extraction directory '$tempDir': $!",
    );

    my $exitStatus = 0;
    my ($out, $err) = capture {
        $exitStatus = system("unzip", "-o", $opts->{in}, "-d", $tempDir);
    };

    if ($exitStatus == -1) {
        rmtree($tempDir) if -d $tempDir;
        EFI::Exception->throw(
            code    => EX_UNAVAILABLE,
            message => "Failed to execute 'unzip': $!",
        );
    }

    if ($exitStatus != 0) {
        my $rc = $exitStatus >> 8;
        rmtree($tempDir) if -d $tempDir;
        chomp($err) if defined $err;
        EFI::Exception->throw(
            code    => $invalidCode,
            message => "unzip failed (exit $rc) for archive '$opts->{in}': " . ($err || "corrupt or unreadable archive"),
        );
    }

    # Find the first xgmml (or out-ext) file
    my $firstFile = "";
    my $wanted = sub {
        my $ext = quotemeta($opts->{out_ext});
        if (not $firstFile and $_ =~ /\.$ext$/i) {
            $firstFile = $File::Find::name;
        }
    };

    find($wanted, $tempDir);

    if (not $firstFile) {
        rmtree($tempDir) if -d $tempDir;
        EFI::Exception->throw(
            code    => $invalidCode,
            message => "Unable to find a file with extension '.$opts->{out_ext}' inside archive '$opts->{in}'",
        );
    }

    if (-f $opts->{out}) {
        unlink $opts->{out} or EFI::Exception->throw(
            code    => EX_IOERR,
            message => "Unable to remove existing destination file '$opts->{out}': $!",
        );
    }

    # Copy the first file to the destination --out file
    copy $firstFile, $opts->{out} or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to copy extracted file '$firstFile' to '$opts->{out}': $!",
    );

    rmtree $tempDir or EFI::Exception->throw(
        code    => EX_IOERR,
        message => "Unable to remove temp dir '$tempDir': $!",
    );
});









#
# isZip
#
# Checks if the given file is a zip file by looking for the magic number.
#
# Parameters:
#    $file - path to input (presumably) zip file
#
# Returns:
#    non-zero if the first four bytes match the zip magic number,
#    zero otherwise (e.g. not a zip file)
#
sub isZip {
    my $file = shift;
    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to check '$file' for zip: $!",
    );
    binmode $fh;
    my $num = "";
    read $fh, $num, 4;
    close $fh;
    return (defined $num && $num =~ m/^PK\x03\x04/) ? 1 : 0;
}


sub validateAndProcessOptions {

    my $desc = "Extracts the first .xgmml (or specified extension) file in the input archive.";

    my $optParser = new EFI::Options(app_name => $0, desc => $desc);

    $optParser->addOption("in=s", 1, "path to zip file", OPT_FILE);
    $optParser->addOption("out=s", 1, "path to output first xgmml file to", OPT_FILE);
    $optParser->addOption("out-ext=s", 0, "file extension to look for (defaults to xgmml)", OPT_FILE);

    if (not $optParser->parseOptions() or $optParser->wantHelp()) {
        if ($optParser->wantHelp()) {
            print $optParser->printHelp();
            exit(EX_OK);
        }
        print STDERR $optParser->printHelp();
        exit(EX_USAGE);
    }

    my $opts = $optParser->getOptions();

    $opts->{out_ext} = "xgmml" if not $opts->{out_ext};

    return $opts;
}


1;
__END__

=head1 unzip_xgmml_file.pl

=head2 NAME

unzip_xgmml_file.pl - unzips a compressed XGMML file

=head2 SYNOPSIS

    unzip_xgmml_file.pl --in <FILE> --out <FILE> [--out-ext <FILE_EXT>]

=head2 DESCRIPTION

B<unzip_xgmml_file.pl> uncompresses the zip file and extracts the first file matching the
specified file extension by C<--out-ext>.  If C<--out-ext> is not specified then the first
XGMML file (with C<.xgmml> extension) is extracted.  This script requires that the system
have the B<unzip> program installed.

=head3 Arguments

=over

=item C<--in>

Path to a zip file.

=item C<--out>

Path to the file where the XGMML file should be extracted to.  If a file at that path
already exists it will be deleted.

=item C<--out-ext>

The file extension in the archive to look for (defaults to C<.xgmml>).

=back

