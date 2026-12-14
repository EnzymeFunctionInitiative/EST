
package EFI::Import::Filter::Taxonomy;

use strict;
use warnings;

use JSON;

use Cwd qw(abs_path);
use File::Basename qw(dirname);
use lib dirname(abs_path(__FILE__)) . "/../../../"; # Import libs
use parent qw(EFI::Import::Filter);

use EFI::Exception;
use EFI::ExitCodes qw(EX_NOINPUT EX_EFI_INVALID_FILTER_SPEC);
use EFI::Sequence::Type qw(is_unknown_sequence);

my %ALLOWED_TAX_FIELDS = map { $_ => 1 } qw(
    domain
    kingdom
    phylum
    class
    tax_order
    taxorder
    family
    genus
    species
);


sub new {
    my $class = shift;
    my %args = @_;

    if (not $args{predef_filter} and not $args{filter_file}) {
        EFI::Exception->throw(
            code    => EX_EFI_INVALID_FILTER_SPEC,
            message => "Require either a predefined filter name or a user-defined filter file",
        );
    }

    my $self = $class->SUPER::new(%args);
    $self->{filter_sql} = {};
    $self->{filter_binds} = {};

    if ($args{predef_filter_file} and -f $args{predef_filter_file}) {
        $self->loadPredefinedFilters($args{predef_filter_file});
    }

    if ($args{predef_filter}) {
        if ($self->{filter_sql}->{$args{predef_filter}}) {
            $self->{filter_clause} = $self->{filter_sql}->{$args{predef_filter}};
            $self->{filter_params} = $self->{filter_binds}->{$args{predef_filter}} || [];
        } else {
            my @avail = sort keys %{ $self->{filter_sql} };
            my $availStr = @avail ? " Available predefined filters: " . join(", ", @avail) . "." : "";
            EFI::Exception->throw(
                code    => EX_EFI_INVALID_FILTER_SPEC,
                message => "Unknown predefined taxonomy filter '$args{predef_filter}'.$availStr",
            );
        }
    } else {
        my ($clause, $params) = $self->parseFilter($args{filter_file});
        $self->{filter_clause} = $clause;
        $self->{filter_params} = $params;
    }

    if (not $self->{filter_clause}) {
        EFI::Exception->throw(
            code    => EX_EFI_INVALID_FILTER_SPEC,
            message => "Unable to apply taxonomy filter because no valid filter conditions were detected",
        );
    }

    return $self;
}


sub applyFilter {
    my $self = shift;
    my $seqs = shift;

    my @ids = $seqs->getAllSequenceIds();
    @ids = grep { not is_unknown_sequence($_) } @ids;
    my $sql = "SELECT accession FROM annotations LEFT JOIN taxonomy ON annotations.taxonomy_id = taxonomy.taxonomy_id WHERE accession IN (<IDS>) AND ($self->{filter_clause})";
    my $matched = $self->getMatchedSequences(\@ids, $sql, $self->{filter_params});

    my $numRemoved = 0;
    foreach my $id (@ids) {
        $seqs->removeSequence($id) and $numRemoved++ if not exists $matched->{$id};
    }

    $self->{stats}->addValue("num_filter_taxonomy", $numRemoved);
    return $numRemoved;
}


sub parseFilter {
    my $self = shift;
    my $filterFile = shift;

    my $filterString = $self->readFile($filterFile);

    my $json = eval { decode_json($filterString) };
    if ($@ || not $json || ref($json) ne "HASH") {
        my $err = $@ ? ": $@" : "";
        chomp $err;
        EFI::Exception->throw(
            code    => EX_EFI_INVALID_FILTER_SPEC,
            message => "Invalid JSON taxonomy filter in '$filterFile'$err",
        );
    }

    return $self->parseFilterJson($json);
}


sub loadPredefinedFilters {
    my $self = shift;
    my $file = shift;

    my $fileContents = $self->readFile($file);

    my $json = eval { decode_json($fileContents) };
    if ($@ || not $json || ref($json) ne "ARRAY") {
        my $err = $@ ? ": $@" : "";
        chomp $err;
        EFI::Exception->throw(
            code    => EX_EFI_INVALID_FILTER_SPEC,
            message => "Invalid JSON predefined taxonomy filter file '$file'$err",
        );
    }

    foreach my $filter (@$json) {
        my ($whereClause, $bindParams) = $self->parseFilterJson($filter);
        $self->{filter_sql}->{$filter->{name}} = $whereClause;
        $self->{filter_binds}->{$filter->{name}} = $bindParams;
    }
}


sub readFile {
    my $self = shift;
    my $file = shift;

    my $fileContents = "";
    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read taxonomy filter file '$file': $!",
    );
    while (my $line = <$fh>) {
        $fileContents .= $line;
    }
    close $fh;

    return $fileContents;
}


sub _parseBool {
    my ($val, $default) = @_;
    return $default unless defined $val;
    if (JSON::is_bool($val)) {
        return $val ? 1 : 0;
    }
    my $lc = lc("$val");
    return 1 if $lc eq "true"  || $lc eq "1";
    return 0 if $lc eq "false" || $lc eq "0" || $lc eq "";
    EFI::Exception->throw(
        code    => EX_EFI_INVALID_FILTER_SPEC,
        message => "Invalid boolean value '$val' in taxonomy filter specification",
    );
}


sub parseFilterJson {
    my $self = shift;
    my $filter = shift;

    if (ref($filter) ne "HASH" || ref($filter->{conditions}) ne "ARRAY" || !@{ $filter->{conditions} }) {
        EFI::Exception->throw(
            code    => EX_EFI_INVALID_FILTER_SPEC,
            message => "Taxonomy filter must be a JSON object with a non-empty 'conditions' array",
        );
    }

    my @conditions;
    my @bindParams;
    foreach my $cond (@{ $filter->{conditions} }) {
        if (ref($cond) ne "HASH" || !defined $cond->{field} || !defined $cond->{value}) {
            EFI::Exception->throw(
                code    => EX_EFI_INVALID_FILTER_SPEC,
                message => "Each taxonomy filter condition must specify 'field' and 'value'",
            );
        }

        my $field = lc($cond->{field});
        if (!exists $ALLOWED_TAX_FIELDS{$field}) {
            EFI::Exception->throw(
                code    => EX_EFI_INVALID_FILTER_SPEC,
                message => "Unsupported taxonomy filter column '$cond->{field}'. Allowed columns: " . join(", ", sort keys %ALLOWED_TAX_FIELDS),
            );
        }

        my $negate = exists $cond->{negate} ? _parseBool($cond->{negate}, 0) : 0;
        my $exact  = exists $cond->{exact}  ? _parseBool($cond->{exact},  1) : 1;
        my $useLike = !$exact;
        my $compOp = $useLike ? ($negate ? "NOT LIKE" : "LIKE") : ($negate ? "!=" : "=");

        push @conditions, "$field $compOp ?";
        push @bindParams, $cond->{value};
    }

    my $op = exists $filter->{operator} ? uc($filter->{operator}) : "OR";
    if ($op ne "AND" && $op ne "OR") {
        EFI::Exception->throw(
            code    => EX_EFI_INVALID_FILTER_SPEC,
            message => "Unsupported taxonomy filter logical operator '$filter->{operator}' (expected 'AND' or 'OR')",
        );
    }
    my $condOp = $op eq "AND" ? " AND " : " OR ";
    my $whereClause = join($condOp, @conditions);

    return ($whereClause, \@bindParams);
}


1;
__END__

=head1 NAME

B<EFI::Import::Filter::Taxonomy> - Perl module for applying taxonomy-based filters to sequence data


=head1 SYNOPSIS

This document describes the JSON file format used by the B<EFI::Import::Filter::Taxonomy> module
to define taxonomy filters. These filters are used to include or exclude sequences based on their
taxonomic classification.


=head1 JSON FILE FORMAT

The predefined JSON file format is an array of filter objects. Each object can define a filter by
name, which can be referenced later.

    [
        {
            "name": "filter_name_1",
            "operator": "AND" | "OR",
            "conditions": [ ... ]
        },
        {
            "name": "filter_name_2",
            "operator": "AND" | "OR",
            "conditions": [ ... ]
        }
    ]

The user-defined JSON file format is a single filter object:

    {
        "name": "user_defined",
        "operator": "AND" | "OR",
        "conditions": [
            {
                "field":"domain",
                "operator":"=",
                "value":"Bacteria"
            }, ...
        ]
    }

=head2 Top-Level Filter Object

Each top-level object in the array represents a single, named filter.

=over

=item B<name> (string, required)

A unique name for the filter. This name is used to load a predefined filter from the file.

=item B<operator> (string, required)

The logical operator that combines the conditions within the filter. Supported values are:

=over

=item C<"AND">: All conditions must be met.

=item C<"OR">: At least one condition must be met.

=back

=item B<conditions> (array of objects, required)

An array of condition objects. Each object defines a single filtering rule.

=back

=head2 Condition Object

Each object within the C<conditions> array defines a specific filtering rule.

=over

=item B<field> (string, required)

The name of the taxonomic field to filter on. Examples include C<"domain">, C<"phylum">, or C<"species">.

=item B<value> (string, required)

The value to match against the specified field.

=item B<negate> (string, optional)

If present and set to C<"true">, the condition is negated. This effectively changes the operator
from equality to inequality (e.g., C<"="> becomes C<"!=">) or from C<"LIKE"> to C<"NOT LIKE">.

=item B<exact> (string, optional)

If present and set to C<"false">, the condition uses SQL's C<LIKE> operator for a pattern match
instead of an exact equality match (C<"=">). When C<exact> is C<"false">>, the C<value> can contain
SQL wildcard characters like C<%> and C<_>. If C<negate> is also C<"true">, it will use C<"NOT LIKE">.

=back


=head1 SUPPORTED OPERATORS

The module translates the JSON filter objects into SQL C<WHERE> clauses. The following operators
are supported based on the combination of the C<negate> and C<exact> fields:

=over

=item B<Exact Match>

Uses the SQL C<=> operator. This is the default if both C<negate> and C<exact> are not specified,
or if C<exact> is not C<"false">.

Example: C<< { "field": "domain", "value": "Bacteria" } >>

SQL equivalent: C<< domain = 'Bacteria' >>

=item B<Not Equal>

Uses the SQL C<!=> operator. This is used when C<negate> is C<"true"> and C<exact> is not C<"false">.

Example: C<< { "field": "domain", "value": "Eukaryota", "negate": "true" } >>

SQL equivalent: C<< domain != 'Eukaryota' >>

=item B<Pattern Match (LIKE)>

Uses the SQL C<LIKE> operator. This is used when C<exact> is C<"false"> and C<negate> is not C<"true">.

Example: C<< { "field": "species", "value": "%metagenome%", "exact": "false" } >>

SQL equivalent: C<< species LIKE '%metagenome%' >>

=item B<Pattern Match (NOT LIKE)>

Uses the SQL C<NOT LIKE> operator. This is used when both C<negate> is C<"true"> and C<exact> is C<"false">.

Example: C<< { "field": "phylum", "value": "Ascomycota", "negate": "true", "exact": "false" } >>

SQL equivalent: C<< phylum NOT LIKE 'Ascomycota' >>

=back


=head1 EXAMPLES

A filter that represents Eukaryota but excludes fungi:

	{
        "name": "eukaroyta_no_fungi",
        "operator": "AND",
        "conditions": [
            {
                "field": "domain",
                "value": "Eukaryota"
            },
            {
                "field": "phylum",
                "value": "Ascomycota",
                "operator": "NOT"
            },
            {
                "field": "phylum",
                "value": "Basidiomycota",
                "operator": "NOT"
            },
            {
                "field": "phylum",
                "value": "Fungi incertae sedis",
                "operator": "NOT"
            },
            {
                "field": "phylum",
                "value": "unclassified Fungi",
                "operator": "NOT"
            },
            {
                "field": "species",
                "value": "%metagenome%",
                "operator": "NOT",
                "exact": false
            }
        ]
    }

A user-defined filter that includes Bacteria only:

    {
        "name": "bacteria",
        "operator": "OR",
        "conditions": [
            {
                "field": "domain",
                "value": "Bacteria"
            }
        ]
    }


=cut

