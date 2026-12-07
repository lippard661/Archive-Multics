use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use Cwd qw(abs_path getcwd);
use Digest::SHA qw(sha256_hex);
use IO::Compress::Gzip qw(gzip $GzipError);
use IO::Uncompress::Gunzip qw(gunzip $GunzipError);
use lib "$FindBin::Bin/../lib";
use Archive::Multics;

# packed9 (backlog/PACKED9-MIGRATION.md): the dense9 octets without the
# last group's fill, its characters padded to an octet,
# ceil(9 * ceil(bits / 9) / 8) octets, as conv9 pack and Multics
# gzip -packed9 write it. Its length gives the character count. Read and
# written raw, in a transfer ("-packed9 N"), and in gzip (MU derivation 3,
# or a stored name ending ".BITCOUNT.packed9"). dense9 stays the default
# for 9-bit data until MR12.10.

sub slurp { my $f = shift; open my $fh, '<:raw', $f or die "$f: $!"; local $/; <$fh> }
sub spew  { my ($f, $s) = @_; open my $fh, '>:raw', $f or die "$f: $!"; print $fh $s; close $fh }
sub gz    { my ($data, %o) = @_; my $out; gzip(\$data => \$out, %o) or die $GzipError; $out }
sub ungz  { my $in = shift; my $out; gunzip(\$in => \$out) or die $GunzipError; $out }

# An independent packer: each character as nine bits, the first $bits
# kept and the rest of the last character zero, the whole characters then
# padded with zero bits to an octet (conv9 pack).
sub p9 {
    my ($chars, $bits) = @_;
    my $b = join '', map { sprintf '%09b', ord } split //, $chars;
    $bits //= length $b;
    $b = substr($b, 0, $bits) . '0' x (9 * int(($bits + 8) / 9) - $bits);
    $b .= '0' x ((8 - length($b) % 8) % 8);
    return pack 'B*', $b;
}
sub p9len { my $bits = shift; int((9 * int(($bits + 8) / 9) + 7) / 8) }

is Archive::Multics::NINE(), 'dense9', 'the default 9-bit form is dense9 (until MR12.10)';

# DENSE9.md's fixture: "abcdefg\n" is 72 bits, where the forms agree.
is unpack('H*', p9("abcdefg\n")), '30988c66432998ce0a', '(reference: the DENSE9.md fixture octets)';
is substr(sha256_hex(p9("abcdefg\n")), 0, 8), 'b983bc28', '(reference: ... and digest)';
is Archive::Multics::_pack9("abcdefg\n", 72, 'packed9'), p9("abcdefg\n"), '_pack9 packed9 at 72 bits';
for my $bits (1 .. 300) {
    my $chars = join '', map { chr(($_ * 37 + 0400) % 01000) } 1 .. int(($bits + 8) / 9);
    my $got = Archive::Multics::_pack9($chars, $bits, 'packed9');
    if ($got ne p9($chars, $bits)) { fail "_pack9 packed9 at $bits bits"; last }
    if (length($got) != p9len($bits)) { fail "packed9 length at $bits bits"; last }
}
pass '_pack9 packed9 agrees with the reference for every bit count to 300';

# An archive with 9-bit data and an odd number of words, and one even.
my $t = 1_790_000_000;
my $src = Archive::Multics->new;
$src->append_component(alpha => "hello\n", time_modified => $t, time_updated => $t) or die;
$src->append_component(nine => join('', map { chr } 0400 .. 0416), time_modified => $t, time_updated => $t)
    or die $src->error;
my $odd = $src->bit_count / 36 % 2 ? $src : undef;
# A component of no data is one header, 25 words: it changes the parity.
unless ($odd) { $src->append_component(pad => '', time_modified => $t, time_updated => $t); $odd = $src }
my $BITS = $odd->bit_count;
is $BITS / 36 % 2, 1, '(reference: an odd number of words)';
$odd->set_encoding('dense9');
my $D9 = $odd->as_string;
my $P9 = substr($D9, 0, int(($BITS + 7) / 8));
is length($D9) - length($P9), 4, '(reference: packed9 is four octets shorter)';
is substr($D9, length $P9), "\0" x 4, '(reference: ... all fill)';
my $even = Archive::Multics->new;
$even->read_string($D9);
$even->append_component(more => '', time_modified => $t, time_updated => $t);
my $E9 = $even->as_string;
is $even->bit_count % 72, 0, '(reference: an even number of words)';

# --- Raw.
{
    my $a = Archive::Multics->new;
    ok $a->read_string($P9), 'raw packed9, 9k + 5 octets: read' or diag $a->error;
    is $a->encoding, 'packed9', '... packed9';
    is $a->bit_count, $BITS, '... bit count';
    is $a->as_string, $P9, '... written back as read';
    is_deeply [ $a->warnings ], [], '... no warnings';
    is $a->get_component('nine')->data, $odd->get_component('nine')->data, '... same characters';
    $a->set_encoding('dense9');
    is $a->as_string, $D9, '... and as dense9';

    ok $a->read_string($D9), 'raw dense9, odd: read';
    is $a->encoding, 'dense9', '... dense9';
    $a->set_encoding('packed9');
    is $a->as_string, $P9, '... and as packed9';

    ok $a->read_string($E9), 'raw, even: read';
    is $a->encoding, 'dense9', '... the default form (the forms are the same octets)';
    my $f = Archive::Multics->new(encoding => 'packed9');
    ok $f->read_string($E9), '... encoding => packed9 given to new()';
    is $f->encoding, 'packed9', '... packed9';
    is $f->as_string, $E9, '... same octets';

    ok !Archive::Multics->new(encoding => 'packed9')->read_string($D9), 'packed9 forced on odd dense9: refused';
    ok !$a->read_string(substr($P9, 0, -1)), 'raw, 9k + 4 octets: refused';
    like $a->error, qr/whole number of 9-octet groups, and a raw packed9 one is that or 5 octets more/, '... says so';
    my $d = Archive::Multics->new(encoding => 'dense9');
    ok !$d->read_string($P9), 'dense9 forced on 9k + 5 octets: refused';
}

# --- Transfer.
{
    my $a = Archive::Multics->new;
    $a->read_string($P9);
    $a->set_encoding('packed9', transfer => 1);
    my $x = $a->as_string;
    like $x, qr/\A-packed9 $BITS\n-sha256 ${\ sha256_hex($P9)}\n/, 'packed9 transfer: header, and sha256 of the packed9 octets';
    my $b = Archive::Multics->new;
    ok $b->read_string($x), '... read' or diag $b->error;
    is $b->encoding, 'packed9', '... packed9';
    ok $b->is_transfer, '... a transfer';
    is $b->bit_count, $BITS, '... bit count';
    (my $short = $x) =~ s/\n[^\n]*\n\z/\n/;
    ok !$b->read_string($short), '... truncated: refused';
    like $b->error, qr/needs ${\ length $P9} \(packed9; truncated/, '... says so';
    (my $wrong = $x) =~ s/-packed9 /-dense9 /;
    ok !$b->read_string($wrong), 'packed9 octets under -dense9: refused';
    ok !$b->read_string("-dense9 36\n-packed9 36\n-sha256 " . ('0' x 64) . "\nAAAAAAA=\n"), 'both -dense9 and -packed9: refused';
    like $b->error, qr/both "-dense9" and "-packed9"/, '... says so';
}

# --- gzip.
{
    my $a = Archive::Multics->new;
    $a->read_string($P9);
    $a->set_gzip(1, name => 'p.archive', derivation => 'packed9');
    my $g = $a->as_string;
    is ungz($g), $P9, 'PACKED9 written: the payload is the packed9 octets';
    my $b = Archive::Multics->new;
    ok $b->read_string($g), '... read back' or diag $b->error;
    is $b->gzip_info->{stored_name}, "p.archive.$BITS.packed9", '... stored name ENTRY.BITCOUNT.packed9';
    is $b->gzip_info->{derivation}, 'packed9', '... derivation packed9';
    is $b->gzip_info->{name}, 'p.archive', '... entry name';
    my $c = Archive::Multics->new;
    $c->read_string($b->as_string);
    is $c->gzip_info->{derivation}, 'packed9', 'rewritten: PACKED9 kept (packed9 in, packed9 out)';
    my $dg = Archive::Multics->new;
    $dg->read_string(gz($D9, Name => "d.archive.$BITS.dense9"));
    $dg->read_string($dg->as_string);
    is $dg->gzip_info->{derivation}, 'dense9', 'a DENSE9 gzip rewritten: DENSE9 (the default)';
    my $tg = Archive::Multics->new;
    $tg->read_string($b->as_string);
    $tg->delete_component('nine');
    my $tg2 = Archive::Multics->new;
    $tg2->read_string($tg->as_string);
    is $tg2->gzip_info->{derivation}, 'byte8', 'PACKED9 with its 9-bit data deleted: BYTE8 (the Multics rule)';

    my $mu = pack('a2 v C C V', 'MU', 6, 1, 3, $BITS);
    ok $b->read_string(gz($P9, ExtraField => $mu)), 'MU derivation 3' or diag $b->error;
    is $b->gzip_info->{derivation}, 'packed9', '... packed9';
    is $b->gzip_info->{bits_from}, 'MU subfield', '... bit count from MU';

    ok !$b->read_string(gz($D9, Name => "p.archive.$BITS.packed9")), 'dense9 octets named .packed9: refused';
    like $b->error, qr/\(packed9\), which is ${\ length $P9} octets; it holds ${\ length $D9}/, '... says so';
    ok !$b->read_string(gz($P9, Name => "p.archive.$BITS.dense9")), 'packed9 octets named .dense9: refused';
    ok $b->read_string(gz($E9, Name => 'e.archive.' . $even->bit_count . '.packed9')), 'even: .packed9 read';
    is $b->gzip_info->{derivation}, 'packed9', '... packed9';

    # Fills other than 0 and 4 (MIGRATION.md): a component of 135 bits,
    # 17 octets packed9, 18 dense9.
    my $nine = join '', map { chr } 0400 .. 0416;
    # The length is of whole characters (convert_packed9_$pack9,
    # encode_base64 -packed9, conv9), not of the bit count: 10 bits is two
    # characters, 18 bits, three octets.
    is Archive::Multics::_octets9(10, 'packed9'), 3, '10 bits: 3 octets packed9, not 2';
    ok !Archive::Multics->new->source_data("\xFF\xC0", bits => 10), '... 2 octets refused';
    my ($ten) = Archive::Multics->new->source_data("\xFF\xC0\0", bits => 10);
    is length($ten), 2, '... 3 accepted: two characters';
    for my $bits (135, 130, 64, 70, 10) {
        my $s = substr($nine, 0, int(($bits + 8) / 9));
        my ($d, %at) = Archive::Multics->new->source_data(p9($s, $bits), bits => $bits);
        is length(p9($s, $bits)), p9len($bits), "(reference: $bits bits, " . length(p9($s, $bits)) . ' octets packed9)';
        ok defined $d, "source_data, packed9, $bits bits" or diag Archive::Multics->error;
        is Archive::Multics::_pack9($d, $at{bit_count}, 'packed9'), p9($s, $bits), '... same bits';
    }
}

# --- Components.
{
    my $a = Archive::Multics->new;
    $a->read_string($P9);
    my $n = $a->get_component('nine');
    is $n->bit_count, 135, '(reference: component "nine" is 135 bits)';
    is $n->packed9, p9($n->{cdata} // $n->data), 'packed9: 17 octets';
    is length($n->dense9), 18, 'dense9: 18';
    like $n->transfer_string('packed9'), qr/\A-packed9 135\n/, 'transfer_string packed9';
    like $n->transfer_string, qr/\A-dense9 135\n/, 'transfer_string: default dense9';

    my $c = Archive::Multics->new;
    my ($d, %at) = $c->source_data($n->packed9, bits => 135);
    is $d, $n->data, 'source_data, bits => 135, 17 octets (packed9): accepted';
    ($d) = $c->source_data($n->dense9, bits => 135);
    is $d, $n->data, '... 18 (dense9): accepted';
    ok !$c->source_data(substr($n->dense9, 0, 16), bits => 135), '16 octets: refused';
    like $c->error, qr/is 18 in dense9 or 17 in packed9/, '... says so';
    ok !$c->source_data($n->dense9, bits => 135, form => 'packed9'), 'form => packed9, dense9 length: refused';
    like $c->error, qr/raw packed9 data of bit count 135 is 17/, '... says so';
    ($d) = $c->source_data($n->transfer_string('packed9'));
    is $d, $n->data, 'a packed9 transfer file as component data';
}

# --- Command.
my $ROOT = abs_path("$FindBin::Bin/..");
my $old = getcwd();
my $dir = abs_path(tempdir(CLEANUP => 1));
chdir $dir or die;
my $CMD = qq{"$^X" "-I$ROOT/lib" "$ROOT/bin/archive"};

spew('q.archive', $D9);
my $out = qx{$CMD -B --p9 d q alpha 2>&1};
like $out, qr/packed9\)/, '--p9 converts a dense9 archive';
my $qbits = Archive::Multics->new(file => 'q.archive')->bit_count;
is length(slurp('q.archive')), p9len($qbits), '... ceil(9 * ceil(bits / 9) / 8) octets';
$out = qx{$CMD -B d q nine 2>&1};
like $out, qr/(?:packed9|dense9)\)/, 'a raw packed9 archive changed: a 9-bit form kept';

spew("p.archive.$BITS.packed9", $P9);
$out = qx{$CMD t p.archive.$BITS.packed9 2>&1};
like $out, qr/nine/, 't on NAME.archive.BITCOUNT.packed9 (from gunzip -N)';
$out = qx{$CMD d p.archive.$BITS.packed9 alpha 2>&1};
like $out, qr/bit count in its name; rename it p\.archive/, '... changing it refused';

spew('w.archive', $P9);
$out = qx{$CMD --export w w.b64 2>&1};
is $out, '', '--export of a raw packed9 archive';
like slurp('w.b64'), qr/\A-packed9 $BITS\n-sha256 ${\ sha256_hex($P9)}\n/, '... a packed9 transfer';
$out = qx{$CMD --import w.b64 wback 2>&1};
is $out, '', '--import of a packed9 transfer';
is slurp('wback.archive'), $P9, '... raw packed9';
spew('v.archive', $D9);
$out = qx{$CMD --p9 --export v v.b64 2>&1};
like slurp('v.b64'), qr/\A-packed9 $BITS\n/, '--p9 --export of a dense9 archive: packed9 transfer';
$out = qx{$CMD --export v v9.b64 2>&1};
like slurp('v9.b64'), qr/\A-dense9 $BITS\n/, '--export of a dense9 archive: dense9 (as read)';
$out = qx{$CMD --gzip --p9 --export v v.gz 2>&1};
is $out, '', '--gzip --p9 --export';
is(Archive::Multics->new(file => 'v.gz')->gzip_info->{stored_name}, "v.archive.$BITS.packed9", '... PACKED9');
is ungz(slurp('v.gz')), $P9, '... payload packed9';

$out = qx{$CMD -9 --p9 t v 2>&1};
like $out, qr/Only one of --dense9, --packed9, --byte8 and --unpacked16/, '-9 with --p9 refused';

# Binary components.
$out = qx{$CMD --p9 --name-bits x v nine 2>&1};
like $out, qr/in packed9 form, bit count 135/, 'x --p9 --name-bits: packed9';
is(slurp('nine.135.packed9'), Archive::Multics->new(file => 'v.archive')->get_component('nine')->packed9,
    '... NAME.BITCOUNT.packed9, 17 octets');
$out = qx{$CMD --name-bits r v nine.135.packed9 2>&1};
is $out, '', 'r --name-bits takes NAME.BITCOUNT.packed9 back';
spew('nine.135.dense9', slurp('nine.135.packed9'));
unlink 'nine.135.packed9';
$out = qx{$CMD --name-bits r v nine.135.dense9 2>&1};
like $out, qr/raw dense9 data of bit count 135 is 18/, '... packed9 octets named .dense9: refused';
rename 'nine.135.dense9', 'nine';
$out = qx{$CMD --bits 135 r v nine 2>&1};
is $out, '', '--bits takes either length (17 octets, packed9)';
$out = qx{$CMD -T --p9 xf v nine 2>&1 </dev/null};
like slurp('nine'), qr/\A-packed9 135\n/, 'x -T --p9: a packed9 transfer file';
$out = qx{$CMD xf v nine 2>&1};
like $out, qr/in dense9 form, bit count 135/, 'x from a dense9 archive: dense9 by default';
is length(slurp('nine')), 18, '... 18 octets';
$out = qx{$CMD xf wback nine 2>&1 </dev/null};
like $out, qr/in packed9 form, bit count 135/, 'x from a packed9 archive: packed9';
is length(slurp('nine')), 17, '... 17 octets';
$out = qx{$CMD -9 xf wback nine 2>&1 </dev/null};
like $out, qr/in dense9 form/, '... -9 asks for dense9';
is(Archive::Multics->new(file => 'wback.archive')->nine_form, 'packed9', 'nine_form: packed9');
is(Archive::Multics->new(file => 'v.archive')->nine_form, 'dense9', '... dense9 (NINE)');

chdir $old;
done_testing;
