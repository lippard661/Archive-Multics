# Archive::Multics

Archive::Multics is a Perl module for reading and writing Multics archive
segments, the format of the Multics `archive` command, together with
`archive`, a Unix version of that command. It works on archives moved
between Multics and Unix with `encode_base64` and `decode_base64`: in
text mode (one byte per 9-bit Multics character), and in dense9 form
(`encode_base64 -dense9`), which keeps every bit, so archives of object
segments survive the round trip.

Archives read and written without changes come out byte for byte
identical, and the command's keys, messages and table layout follow
`archive` on Multics MR12.9, so `archive tl` on Unix prints what `ac tl`
prints on Multics.

## OpenBSD installation

The OpenBSD package is `p5-Archive-Multics-0.10.tgz`:

    pkg_add ./p5-Archive-Multics-0.10.tgz

It installs the module, `/usr/local/bin/archive`, and the manual pages
archive(1) and Archive::Multics(3p). The package is architecture
independent; on other platforms it can be installed with `install.pl`
from the distribute repository.

## Standard installation

    perl Makefile.PL
    make
    make test
    make install

## Usage

The command takes a Multics key, an archive path (`.archive` is added if
missing) and component paths:

    archive t  bound_foo_.s        # table of contents
    archive tl bound_foo_.s        # long form
    archive x  bound_foo_.s foo.pl1
    archive u  bound_foo_.s        # replace components with newer files
    archive a  new foo.pl1 bar.pl1 # create an archive

All the Multics keys are supported: `t tl tb tlb`, `a ad adf ca cad cadf`,
`r rd rdf cr crd crdf`, `u ud udf cu cud cudf`, `d cd`, `x xd xdf xf`.
Quoted star names (`archive t '*'`) follow Multics star rules. See
`archive(1)` for details, options and the differences from Multics.

From Perl:

    use Archive::Multics;

    my $ar = Archive::Multics->new(tz => 'America/Phoenix');
    $ar->read('bound_foo_.s.archive') or die $ar->error;
    for my $c ($ar->list_components) {
        printf "%-32s %8d\n", $c->name, $c->bit_count;
    }
    print $ar->get_component('foo.pl1')->data;
    $ar->add_file('bar.pl1', action => 'update');
    $ar->write or die $ar->error;

## Notes

- Header dates carry no time zone. They are read and written in the local
  zone unless another is given (`-z`, `tz`); use the zone of the Multics
  site that wrote the archive.
- Two-digit years are 1971-2070 (71-99 are 19yy, 00-70 20yy), the rule
  of MCR10207 for Multics MR12.10. Multics MR12.8 uses 30 as the cutoff,
  and so misreads dates from 2030 on; `-P 30` reproduces it, and `-P 50`
  the RFC 5322 rule that was the default before 0.10. With --exl option,
  uses four-digit years and UTC timestamps as proposed in MCR10207.
- --convert [original|utc] option with --exl allows conversion of time
  stamp format in both directions.
- Two transfer forms are read, and detected automatically. In text mode
  (byte8) each 9-bit Multics character becomes one byte and its 9th bit
  is lost: source archives lose nothing, but binary components such as
  object segments are silently corrupted. In dense9 form (Multics
  `encode_base64 -dense9`) every bit is kept. `archive --import` turns a
  `-dense9` transfer file into a raw dense9 archive, and `--export` turns
  an archive into a transfer file for `decode_base64`. Text components
  extract as ordinary files and binary ones as raw dense9, so SHA-256
  digests match `sha256 -byte8` and `sha256 -dense9` on Multics; `-T`
  extracts binaries as transfer files that can be put back bit for bit;
  a raw one goes back with `--bits N`, the bit count printed on
  extraction.
  `-B` prints an archive's bit count.
- Gzipped archives, as the Multics `gzip` and `gunzip` commands write and
  read them (BYTE8 for text, DENSE9 with the bit count in the stored
  name), are read by every key and written back gzipped; `--gzip` makes
  new ones, `--gzip --export` writes a gzip file for Multics, and
  `--import` takes a gzip file or base64 of one. UNPACKED16 (`gzip
  -unpacked16`, two octets a character) is read too, gzipped or raw (as
  `gunzip -N` leaves it), and written only with `--u16`: MR12.9's
  gunzip silently misreads it.
- packed9 (the dense9 octets without the last group's fill, as `conv9
  pack` and `gzip -packed9` write them) is read raw, as a `-packed9`
  transfer, and as PACKED9 gzip, and written with `--p9`. dense9 stays
  the default for 9-bit data until Multics MR12.10, then packed9.
- Archives downloaded from the MIT Multics source site end with Bull's
  copyright notice, appended as a malformed extra component. It is
  recognized, ignored with a warning, and left out of anything written.
- `-S` (`--salvage`) reads damaged archives as far as possible, for
  example ones whose padding NUL bytes were lost in transfer.
- There is no `ac` short name, since `ac` is the login accounting
  command, ac(8), on OpenBSD.
- On OpenBSD, `archive` runs under pledge(2) and unveil(2).

The archive format is described in `docs/FORMAT.md`.

## Requirements

Perl 5.10 or later; core modules only.

## License

BSD 3-Clause; see the LICENSE file.

## Author

Jim Lippard directing Claude Opus 5.5.
