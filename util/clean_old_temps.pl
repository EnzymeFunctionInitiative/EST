#!perl

# Removes all of the intermediate temp files that won't be utilized by future runs.

use strict;
use warnings;

use FindBin;
use File::Find;

use lib "$FindBin::Bin/../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT);

my %filesToRemove = (
    "sorted.alphabetized.blastfinal.tab" => 1,
    "alphabetized.blastfinal.tab" => 1,
    "blastfinal.tab" => 1,
    "unsorted.1.out" => 1,
    "mux.out" => 1,
);

my %dirsToRemove = (
    "blastout" => 1,
    "fractions" => 1,
    "rdata" => 1,
);

my @patternsToRemove = (
    sub { return $_[0] =~ m/^database\./; },
);

my %files;
my %dirs;

run_cli(sub {
    if (scalar @ARGV < 1) {
        EFI::Exception->throw(code => EX_USAGE, message => "An input directory must be specified.");
    }

    my $dir = $ARGV[0];
    if (not -d $dir) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Input directory '$dir' does not exist.");
    }

    my $hasNumberFormat = eval { require Number::Format; 1; };

    my $removalSize = 0;

    find(\&wanted, $dir);

    map { print "rm $_\n"; $removalSize += $files{$_}; } sort keys %files;
    map { print "rm -rf $_\n"; $removalSize += $dirs{$_} } sort keys %dirs;

    if ($hasNumberFormat) {
        $removalSize = Number::Format::format_number($removalSize);
    }
    print "# TOTAL REMOVAL SIZE: $removalSize\n";
});


sub wanted {
    if (exists($filesToRemove{$_})) {
        $files{$File::Find::name} = -s $File::Find::name;
    }
    elsif (exists($dirsToRemove{$_})) {
        $dirs{$File::Find::name} = 0; #-s $File::Find::name;
    }
    else {
        foreach my $patFn (@patternsToRemove) {
            $files{$File::Find::name} = -s $File::Find::name if (&$patFn($_));
        }
    }
}


