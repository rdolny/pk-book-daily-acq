#!/usr/bin/perl

# scal-mapowania.pl - dokleja pola z koha/mapowania-pk.yaml do domyślnego
# mappings.yaml Koha i wypisuje wynik na standardowe wyjście.
#
#   perl koha/scal-mapowania.pl [domyślny mappings.yaml] > mappings.yaml
#
# Bez argumentu bierze plik z instalacji Koha z pakietu Debiana. Przerywa,
# gdy któreś nowe pole z mapowania-pk.yaml już jest w pliku domyślnym albo
# gdy sekcja "zmiany" albo "usun" dotyczy pola, którego tam nie ma.

use v5.36;

use File::Basename qw( dirname );
use YAML::XS       qw( LoadFile Dump );

my $domyslny = shift
  // '/usr/share/koha/intranet/cgi-bin/admin/searchengine/elasticsearch/mappings.yaml';
my $pk = dirname(__FILE__) . '/mapowania-pk.yaml';

my $mapowania = LoadFile($domyslny);
my $dodatki   = LoadFile($pk);

my $zmiany = delete $dodatki->{zmiany} // {};
my $usun   = delete $dodatki->{usun}   // {};

for my $indeks ( sort keys %$dodatki ) {
    die "Brak indeksu $indeks w $domyslny\n" unless $mapowania->{$indeks};
    for my $pole ( sort keys %{ $dodatki->{$indeks} } ) {
        die "Pole $indeks/$pole już jest w $domyslny\n"
          if exists $mapowania->{$indeks}{$pole};
        $mapowania->{$indeks}{$pole} = $dodatki->{$indeks}{$pole};
    }
}

for my $indeks ( sort keys %$zmiany ) {
    for my $pole ( sort keys %{ $zmiany->{$indeks} } ) {
        die "Zmiana pola $indeks/$pole, którego nie ma w $domyslny\n"
          unless exists $mapowania->{$indeks}{$pole};
        my $z = $zmiany->{$indeks}{$pole};
        $mapowania->{$indeks}{$pole}{$_} = $z->{$_} for keys %$z;
    }
}

for my $indeks ( sort keys %$usun ) {
    for my $pole ( @{ $usun->{$indeks} } ) {
        die "Usunięcie pola $indeks/$pole, którego nie ma w $domyslny\n"
          unless exists $mapowania->{$indeks}{$pole};
        delete $mapowania->{$indeks}{$pole};
    }
}

print "# Wygenerowane przez pk-book-daily-acq/koha/scal-mapowania.pl\n",
  "# z $domyslny i mapowania-pk.yaml. Nie edytować ręcznie.\n",
  Dump($mapowania);
