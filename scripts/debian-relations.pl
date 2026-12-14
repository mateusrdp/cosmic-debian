#!/usr/bin/perl
# Keeps the runtime relations of built packages at "at least version X", so
# library upgrades in Debian unstable never make them uninstallable and force a
# rebuild. Upper bounds only exist where config/pins.json pins a compatible
# range backed by evidence of an incompatibility.
#
# Usage:
#   debian-relations.pl control   CONFIG_DIR SOURCE_NAME debian/control
#   debian-relations.pl substvars debian/*.substvars
#   debian-relations.pl verify    CONFIG_DIR PACKAGE.deb...

use strict;
use warnings;

use JSON::PP qw(decode_json);

my @RUNTIME_FIELDS = qw(Pre-Depends Depends Recommends Suggests);
my @BUILD_FIELDS   = qw(Build-Depends Build-Depends-Arch Build-Depends-Indep);
my $OPERATOR       = qr/<<|<=|>=|>>|=|<|>/;

# Exact versions become lower bounds and upper bounds are dropped. Each change
# is reported as a workflow warning so dropped bounds can be reviewed for
# documented incompatibilities (and pinned if needed).
sub relax {
    my ($relations, $context) = @_;
    my $relaxed = $relations =~ s/\(\s*=\s*/(>= /gr;
    $relaxed =~ s/\s*\(\s*(?:<<|<=|<)\s*[^)]*\)//g;
    print "::warning title=Relaxed dependency::$context: '$relations' became '$relaxed'\n"
      if $relaxed ne $relations;
    return $relaxed;
}

# Splits a relation field into its comma-separated clauses. Commas never occur
# inside a clause, substitution variables included.
sub clauses {
    my ($field) = @_;
    return grep { length } map { s/^\s+|\s+$//gr } split /,/, $field // '';
}

sub clause_package {
    my ($clause) = @_;
    return $clause =~ /^([a-z0-9][a-z0-9+.-]*)/ ? $1 : '';
}

sub load_json {
    my ($path) = @_;
    open my $fh, '<', $path or die "Cannot read $path: $!\n";
    local $/;
    return decode_json(<$fh>);
}

sub active_pins {
    my ($config_dir) = @_;
    my @pins = grep { $_->{pinned} } @{ load_json("$config_dir/pins.json")->{pins} };
    for my $pin (@pins) {
        my $what = "Pin of $pin->{dependency} for $pin->{package}";
        die "$what has no evidence\n" unless $pin->{evidence};
        die "$what has an invalid range '$pin->{compatible}'\n"
          unless $pin->{compatible} =~ /^\s*$OPERATOR\s*\S+\s*$/;
    }
    return @pins;
}

sub pin_relation {
    my ($pin) = @_;
    my ($operator, $version) = $pin->{compatible} =~ /^\s*($OPERATOR)\s*(\S+)/;
    return "$pin->{dependency} ($operator $version)";
}

# Applies the edits that target this paragraph (by Source or Package name) to
# the given relation fields, optionally relaxing existing relations first.
sub edit_fields {
    my ($paragraph, $name, $fields, $relax, @edits) = @_;
    for my $field (@$fields) {
        my @clauses = clauses($paragraph->{$field});
        @clauses = map { relax($_, "$name $field") } @clauses if $relax;
        for my $edit (grep { $_->{package} eq $name && $_->{field} eq $field } @edits) {
            @clauses = grep { clause_package($_) ne $edit->{remove} } @clauses
              if defined $edit->{remove};
            push @clauses, $edit->{add}
              if defined $edit->{add} && !grep { $_ eq $edit->{add} } @clauses;
        }
        if (@clauses) {
            $paragraph->{$field} = join ', ', @clauses;
            print "$name $field: $paragraph->{$field}\n";
        }
        else {
            delete $paragraph->{$field};
        }
    }
}

sub edit_control {
    my ($config_dir, $source_name, $control_file) = @_;

    # Only needed in the build container, where prepare-source.sh installs it.
    require Dpkg::Control::Info;

    my ($source) = grep { $_->{name} eq $source_name }
      @{ load_json("$config_dir/sources.json")->{sources} };
    die "Unknown source '$source_name' in sources.json\n" unless $source;

    my @edits = (
        @{ $source->{control} // [] },
        map { { package => $_->{package}, field => 'Depends', add => pin_relation($_) } }
          active_pins($config_dir),
    );

    my $control = Dpkg::Control::Info->new($control_file);

    # Build relations are edited as-is: their exact versions (debhelper-compat)
    # are build-time requirements, not runtime ones.
    my $source_paragraph = $control->get_source;
    edit_fields($source_paragraph, $source_paragraph->{Source}, \@BUILD_FIELDS, 0, @edits);

    for my $package ($control->get_packages) {
        edit_fields($package, $package->{Package}, \@RUNTIME_FIELDS, 1, @edits);
    }

    open my $fh, '>', $control_file or die "Cannot write $control_file: $!\n";
    $control->output($fh);
    close $fh or die "Cannot write $control_file: $!\n";
}

sub relax_substvars {
    # An unmatched shell glob arrives literally when a package has no substvars.
    for my $file (grep { -e } @_) {
        open my $in, '<', $file or die "Cannot read $file: $!\n";
        my @lines = map {
            my ($name, $assign, $value) = /^([^?=]+)(\??=)(.*)$/;
            defined $name && $name =~ /:(?:Pre-Depends|Depends|Recommends|Suggests)$/
              ? $name . $assign . relax($value, "$file $name") . "\n"
              : $_
        } <$in>;
        close $in;

        open my $out, '>', $file or die "Cannot write $file: $!\n";
        print {$out} @lines;
        close $out or die "Cannot write $file: $!\n";
    }
}

sub deb_field {
    my ($deb, $field) = @_;
    open my $fh, '-|', 'dpkg-deb', '--field', $deb, $field or die "dpkg-deb failed on $deb: $!\n";
    local $/;
    my $value = <$fh> // '';
    close $fh or die "dpkg-deb failed on $deb\n";
    return $value;
}

# Safety net after the build: any relation that is not a lower bound must be an
# active pin, otherwise the release would block upgrades of that dependency.
sub verify_packages {
    my ($config_dir, @debs) = @_;
    my %pinned = map { ("$_->{package} " . pin_relation($_)) => 1 } active_pins($config_dir);

    my $failed = 0;
    for my $deb (@debs) {
        my ($package) = deb_field($deb, 'Package') =~ /(\S+)/;
        for my $field (@RUNTIME_FIELDS) {
            for my $alternative (map { split /\s*\|\s*/ } clauses(deb_field($deb, $field))) {
                my ($name, $operator, $version) =
                  $alternative =~ /^([^\s:(]+)(?::\S+)?\s*\(\s*($OPERATOR)\s*([^)\s]+)\s*\)/
                  or next;
                next if $operator =~ /^(?:>=|>>|>)$/;
                next if $pinned{"$package $name ($operator $version)"};
                print "::error title=Unpinned upper bound::$package $field has "
                  . "'$alternative'; relax it or pin it in config/pins.json\n";
                $failed = 1;
            }
        }
    }
    exit $failed;
}

my $command = shift @ARGV // '';
if    ($command eq 'control')   { edit_control(@ARGV) }
elsif ($command eq 'substvars') { relax_substvars(@ARGV) }
elsif ($command eq 'verify')    { verify_packages(@ARGV) }
else                            { die "Usage: $0 control|substvars|verify ...\n" }
