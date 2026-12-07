use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use Cwd qw(abs_path getcwd);
use Digest::SHA qw(sha256_hex);
use MIME::Base64 qw(encode_base64 decode_base64);
use IO::Compress::Gzip qw(gzip $GzipError);
use lib "$FindBin::Bin/../lib";
use Archive::Multics;

# unpacked16: each 9-bit character as two octets, big-endian, the first 0
# or 1, as Multics gzip -unpacked16 (and conv9 unpack) writes it. Read raw,
# or in gzip (MU derivation 2, or a stored name ending
# ".BITCOUNT.unpacked16"); written raw as read, and as gzip only on request.

my $ROOT = abs_path("$FindBin::Bin/..");
sub slurp { my $f = shift; open my $fh, '<:raw', $f or die "$f: $!"; local $/; <$fh> }
sub spew  { my ($f, $s) = @_; open my $fh, '>:raw', $f or die "$f: $!"; print $fh $s; close $fh }
sub gz    { my ($data, %o) = @_; my $out; gzip(\$data => \$out, %o) or die $GzipError; $out }

my $raw = slurp("$ROOT/t/data/bound_secure_hash_.dense9");   # 207000 bits, 9-bit data
my $SHA = '7304884dc07cd06097420f2b5204d39b34b7545e09eea6765e89587a1d1c3252';
my $BITS = 207000;

# An independent encoder: walk the dense9 bits nine at a time and write
# each character as 16 bits, high-order first (conv9's v >> 8, then v).
sub u16_of_dense9 {
    my ($oct, $bits) = @_;
    my $b = substr(unpack('B*', $oct), 0, $bits);
    return pack 'B*', join '', map { '0000000' . $_ } unpack '(a9)*', $b;
}
my $U16 = u16_of_dense9($raw, $BITS);
is length($U16), 2 * $BITS / 9, '(reference: two octets a character)';

my $t = 1_790_000_000;
my $src = Archive::Multics->new;
$src->append_component(alpha => "hello\n", time_modified => $t, time_updated => $t) or die;
$src->append_component(beta  => "world\n", time_modified => $t, time_updated => $t) or die;
my $b8 = $src->as_string;                                   # a byte8 source archive

# --- Raw unpacked16.
{
    my $a = Archive::Multics->new;
    ok $a->read_string($raw), 'dense9 archive read';
    $a->set_encoding('unpacked16');
    my $u = $a->as_string;
    is $u, $U16, 'written as unpacked16: identical to the independent encoder';
    is substr($u, 0, 16), "\0\x0C\0\x0A\0\x0A\0\x0A\0\x0F\0\x0A\0\x09\0\x09",
        '... archive_data_$ident as eight pairs';

    my $b = Archive::Multics->new;
    ok $b->read_string($U16), 'raw unpacked16 recognized' or diag $b->error;
    is $b->encoding, 'unpacked16', '... encoding unpacked16';
    is $b->bit_count, $BITS, '... bit count';
    ok !$b->is_gzip && !$b->is_transfer, '... neither gzip nor a transfer';
    is $b->as_string, $U16, '... written back as read';
    $b->set_encoding('dense9', transfer => 0);
    is sha256_hex($b->as_string), $SHA, '... same characters as the dense9 original';

    my $c = Archive::Multics->new;
    ok $c->read_string(pack 'n*', unpack 'C*', $b8), 'a byte8 archive in unpacked16 form';
    is $c->encoding, 'unpacked16', '... encoding unpacked16';
    $c->set_encoding('byte8');
    is $c->as_string, $b8, '... same characters';

    my $e = Archive::Multics->new(encoding => 'unpacked16');
    ok $e->read_string($U16), 'encoding => unpacked16 given to new()';
    ok !Archive::Multics->new(encoding => 'unpacked16')->read_string($b8), '... and byte8 data then refused';
}

# --- Damage.
{
    my $a = Archive::Multics->new;
    ok !$a->read_string($U16 . "\0"), 'odd octet count refused';
    is $a->error_code, 'not_archive', '... not_archive';
    like $a->error, qr/whole number of 2-octet characters/, '... says so';

    my $bad = $U16;
    substr($bad, 2 * 1000, 1) = "\x02";
    ok !$a->read_string($bad), 'a first octet above 1 refused';
    like $a->error, qr/character 1001 is above 1/, '... names the character';

    ok !$a->read_string(substr($U16, 0, length($U16) - 8)), 'truncated (last component cut short) refused';
    is $a->error_code, 'archive_fmt_err', '... archive_fmt_err';

    my $big = substr($U16, 0, 16) . ("\0" x (Archive::Multics::MAX_U16_OCTETS() - 14));
    ok !$a->read_string($big), 'more than one segment refused';
    like $a->error, qr/at most 2088960/, '... says so';

    ok !eval { $a->set_encoding('unpacked16', transfer => 1); 1 }, 'no transfer form';
}

# --- gzip.
{
    my $a = Archive::Multics->new;
    $a->read_string($raw);
    $a->set_gzip(1, name => 'bsh.archive');
    $a->set_gzip(1, derivation => 'unpacked16');
    my $g = $a->as_string;
    my $b = Archive::Multics->new;
    ok $b->read_string($g), 'UNPACKED16 gzip written and read back' or diag $b->error;
    is $b->gzip_info->{stored_name}, "bsh.archive.$BITS.unpacked16", '... stored name ENTRY.BITCOUNT.unpacked16';
    is $b->gzip_info->{name}, 'bsh.archive', '... entry name';
    is $b->gzip_info->{derivation}, 'unpacked16', '... derivation unpacked16';
    is $b->gzip_info->{bits_from}, 'stored name', '... bit count from the stored name';
    is $b->bit_count, $BITS, '... bit count';
    my $inner = '';
    {
        require Compress::Raw::Zlib;
        IO::Uncompress::Gunzip::gunzip(\$g => \$inner) if eval { require IO::Uncompress::Gunzip; 1 };
    }
    is $inner, $U16, '... payload is the unpacked16 octets';

    # Rewritten: the automatic rule, not the form read.
    my $c = Archive::Multics->new;
    $c->read_string($b->as_string);
    is $c->gzip_info->{derivation}, 'dense9', 'rewritten: DENSE9 by the automatic rule';
    my $d = Archive::Multics->new;
    $d->read_string(gz(pack('n*', unpack 'C*', $b8), Name => 'src.archive.' . 9 * length($b8) . '.unpacked16'));
    is $d->gzip_info->{derivation}, 'unpacked16', 'a text archive in UNPACKED16 read';
    $d->read_string($d->as_string);
    is $d->gzip_info->{derivation}, 'byte8', '... rewritten as BYTE8';

    # An MU subfield (derivation 2), with no name.
    my $mu = pack('a2 v C C V', 'MU', 6, 1, 2, $BITS);
    ok $b->read_string(gz($U16, ExtraField => $mu)), 'MU derivation 2' or diag $b->error;
    is $b->gzip_info->{derivation}, 'unpacked16', '... unpacked16';
    is $b->gzip_info->{bits_from}, 'MU subfield', '... bit count from MU';
    ok !$b->read_string(gz($U16, ExtraField => pack('a2 v C C V', 'MU', 6, 1, 4, $BITS))), 'MU derivation 4 refused';
    like $b->error, qr/unknown derivation \(4\)/, '... says so';
    ok !$b->read_string(gz($U16, ExtraField => pack('a2 v C C V', 'MU', 6, 1, 2, $BITS + 36))), 'MU bit count wrong';
    like $b->error, qr/which is 46008 octets; it holds 46000/, '... octet count 2 * ceil(bits / 9)';

    ok !$b->read_string(gz(substr($U16, 0, -2), Name => "x.archive.$BITS.unpacked16")), 'one character short';
    is $b->error_code, 'bad_gzip', '... bad_gzip';
    ok !$b->read_string(gz($raw, Name => "x.archive.$BITS.unpacked16")), 'a DENSE9 payload named unpacked16 refused';

    # ".packed9" is PACKED9 (t/20-packed9.t); for an even number of words
    # its octets are DENSE9's.
    ok $b->read_string(gz($raw, Name => "bsh.archive.$BITS.packed9")), 'stored name .packed9, an even number of words';
    is $b->gzip_info->{derivation}, 'packed9', '... packed9';
    is $b->gzip_info->{name}, 'bsh.archive', '... entry name';

    # With no MU and an ordinary name, an unpacked16 payload is still
    # recognized by its first octets.
    ok $b->read_string(gz($U16, Name => 'bsh.archive')), 'UNPACKED16 payload with a plain name: detected';
    is $b->bit_count, $BITS, '... bit count';
}

# --- Command.
my $old = getcwd();
my $dir = abs_path(tempdir(CLEANUP => 1));
chdir $dir or die;
my $CMD = qq{"$^X" "-I$ROOT/lib" "$ROOT/bin/archive"};

spew("bsh.archive.$BITS.unpacked16", $U16);
my $out = qx{$CMD tb bsh.archive.$BITS.unpacked16 2>&1};
like $out, qr/sha256/, 't on NAME.archive.BITCOUNT.unpacked16 (from gunzip -N)';
$out = qx{$CMD d bsh.archive.$BITS.unpacked16 sha256 2>&1};
like $out, qr/bit count in its name; rename it bsh\.archive/, '... changing it refused';
spew('bsh.archive.206964.unpacked16', $U16);
$out = qx{$CMD tb bsh.archive.206964.unpacked16 2>&1};
like $out, qr/named for bit count 206964/, '... a name that disagrees with the contents refused';

spew('u.archive', $U16);
$out = qx{$CMD -B d u bound_secure_hash_.bind 2>&1};
like $out, qr/\(\d+ words, unpacked16\)/, 'a change to a raw unpacked16 archive keeps the form';
$out = qx{$CMD -B -9 d u sha256 2>&1};
like $out, qr/dense9\)/, '... -9 converts it';
spew('v.archive', $raw);
$out = qx{$CMD -B --u16 d v sha256 2>&1};
like $out, qr/unpacked16\)/, '--u16 converts a dense9 archive';
is substr(slurp('v.archive'), 0, 4), "\0\x0C\0\x0A", '... unpacked16 octets';

$out = qx{$CMD -9 --unpacked16 t v 2>&1};
like $out, qr/Only one of --dense9, --packed9, --byte8 and --unpacked16/, '-9 with --unpacked16 refused';
is $? >> 8, 2, '... status 2';

# gzip.
spew('w.archive', $raw);
$out = qx{$CMD --gzip --u16 --export w w.gz 2>&1};
is $out, '', '--gzip --u16 --export';
my $wg = Archive::Multics->new(file => 'w.gz');
is $wg->gzip_info->{stored_name}, "w.archive.$BITS.unpacked16", '... UNPACKED16, stored name';
$out = qx{$CMD --import w.gz wback 2>&1};
is $out, '', '--import of an UNPACKED16 gzip';
is slurp('wback.archive'), $U16, '... raw unpacked16, as carried';
$out = qx{$CMD --u16 --export w w.b64 2>&1};
like $out, qr/no transfer form; use --unpacked16 with --gzip/, '--u16 --export without --gzip refused';
ok !-e 'w.b64', '... nothing written';
$out = qx{$CMD --export wback wback.b64 2>&1};
is $out, '', '--export of a raw unpacked16 archive';
like slurp('wback.b64'), qr/\A-dense9 $BITS\n-sha256 $SHA\n/, '... a dense9 transfer, with sha256 -dense9 of the segment';

spew('x.archive.gz', slurp('w.gz'));
$out = qx{$CMD -B d x sha256 2>&1};
like $out, qr/gzip, DENSE9/, 'a change to an UNPACKED16 gzip archive writes DENSE9 (automatic rule)';
spew('y.archive.gz', slurp('w.gz'));
$out = qx{$CMD -B --u16 d y sha256 2>&1};
like $out, qr/gzip, UNPACKED16/, '... --u16 keeps UNPACKED16';

chdir $old;
done_testing;
