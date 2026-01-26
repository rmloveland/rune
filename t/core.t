use strict;
use warnings;
use Test::More;

require "./rvi.pl";

sub buf { join "\n", @{$_[0]->{lines}} }

sub inv_ok {
    my ($E, $name) = @_;
    ok(@{$E->{lines}} >= 1, "$name: lines non-empty");
    ok($E->{cy} >= 0 && $E->{cy} <= $#{$E->{lines}}, "$name: cy in range");
    my $len = length($E->{lines}[ $E->{cy} ]);
    ok($E->{cx} >= 0 && $E->{cx} <= $len, "$name: cx in range");
}

# --- Insert burst + undo ---
{
    my $E = Viedit::Core::mk_state(lines => ['hello'], cx => 0, cy => 0);
    Viedit::Core::enter_insert($E, 'before');

    Viedit::Core::undo_save($E);
    Viedit::Core::insert_char($E, 'a');
    Viedit::Core::undo_save($E); # should NOT overwrite in insert burst
    Viedit::Core::insert_char($E, 'b');
    Viedit::Core::insert_char($E, 'c');

    is(buf($E), "abchello", "inserted abc at start");
    is_deeply([$E->{cx}, $E->{cy}], [3,0], "cursor advanced");
    inv_ok($E, "after insert");

    ok(Viedit::Core::undo_restore($E), "undo restore works");
    is(buf($E), "hello", "undo restored original");
    is_deeply([$E->{cx}, $E->{cy}], [0,0], "cursor restored");
    is($E->{mode}, 'NORMAL', "undo returns to NORMAL");
    inv_ok($E, "after undo");
}

# --- Backspace merge ---
{
    my $E = Viedit::Core::mk_state(lines => ['ab','cd'], cx => 0, cy => 1);
    Viedit::Core::undo_save($E);
    Viedit::Core::backspace($E);
    is(buf($E), "abcd", "backspace at bol merges lines");
    is_deeply([$E->{cy}, $E->{cx}], [0,2], "cursor at merge point");
    inv_ok($E, "after merge");
}

# --- dd on only line (delete_line) ---
{
    my $E = Viedit::Core::mk_state(lines => ['x'], cx => 0, cy => 0);
    Viedit::Core::undo_save($E);
    Viedit::Core::delete_line($E);
    is(buf($E), "", "buffer becomes single empty line");
    ok($E->{has_yank}, "line yanked");
    is($E->{yank_line}, "x", "yank contains deleted line");
    is_deeply([$E->{cy}, $E->{cx}], [0,0], "cursor reset");
    inv_ok($E, "after delete only line");
}

# --- paste below ---
{
    my $E = Viedit::Core::mk_state(lines => ['one','two'], cx => 0, cy => 0);
    Viedit::Core::yank_line($E);         # yank "one"
    Viedit::Core::undo_save($E);
    ok(Viedit::Core::paste_line_below($E), "paste succeeded");
    is(buf($E), "one\none\ntwo", "pasted yanked line below");
    is_deeply([$E->{cy}, $E->{cx}], [1,0], "cursor moved to pasted line");
    inv_ok($E, "after paste");
}

# --- search across lines ---
{
    my $E = Viedit::Core::mk_state(lines => ['aa','bb target','cc'], cx => 0, cy => 0);
    Viedit::Core::set_last_search($E, "target");
    ok(Viedit::Core::search_next($E), "search_next found target");
    is_deeply([$E->{cy}, $E->{cx}], [1,3], "cursor at match start");
    inv_ok($E, "after search");
}

done_testing;
