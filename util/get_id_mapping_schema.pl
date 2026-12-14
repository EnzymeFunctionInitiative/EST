#!perl -w
use strict;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long;

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_UNAVAILABLE);

run_cli(sub {
    eval { require Biocluster::IdMapping::Builder; 1; } or EFI::Exception->throw(
        code    => EX_UNAVAILABLE,
        message => "Required module Biocluster::IdMapping::Builder is not installed",
    );

    my ($cfgFile);
    my $ok = GetOptions("config=s", \$cfgFile);
    if (!$ok) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid command-line options");
    }

    if ((not defined $cfgFile or not -f $cfgFile) and exists $ENV{EFICONFIG}) {
        $cfgFile = $ENV{EFICONFIG};
    }

    if (not defined $cfgFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "--config=file_path option must be provided");
    }
    if (not -f $cfgFile) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Config file '$cfgFile' does not exist");
    }

    my $mapBuilder = Biocluster::IdMapping::Builder->new(config_file_path => $cfgFile, build_dir => "none");
    my $schema = $mapBuilder->getTableSchema();

    print $schema->getCreateSql();
    print "\n\n\n";
});

