
package EFI::Import::Filter;

use strict;
use warnings;

use Cwd qw(abs_path);
use File::Basename qw(dirname);
use lib dirname(abs_path(__FILE__)) . "/../../"; # Import libs

use EFI::Database::Util;
use EFI::Exception;
use EFI::ExitCodes qw(EX_SOFTWARE);


sub new {
    my $class = shift;
    my %args = @_;

    if (not $args{dbh}) {
        EFI::Exception->throw(
            code    => EX_SOFTWARE,
            message => "Unable to create filter: missing dbh param",
        );
    }

    my $self = {};
    $self->{dbh} = $args{dbh};
    $self->{stats} = $args{stats} || DummyStats->new;
    $self->{db_util} = new EFI::Database::Util(dbh => $self->{dbh});

    bless($self, $class);

    return $self;
}


sub applyFilter {
    my $self = shift;
    my $ids = shift;
    return $ids;
}


# return hash ref of sequences that matched a specific SQL query
sub getMatchedSequences {
    my $self = shift;
    my $ids = shift;
    my $sqlPattern = shift;
    my $bindParams = shift || [];

    my $matched = $self->{db_util}->batchRetrieveIds($ids, $sqlPattern, "accession", 0, $bindParams);

    return $matched;
}


package DummyStats;


sub new {
    my $class = shift;
    my $self = {};
    bless($self, $class);
    return $self;
}


sub addValue {
    my $self = shift;
}


1;

