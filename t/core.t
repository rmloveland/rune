use strict;
use warnings;
use File::Temp qw(tempfile);
use Test::More;

require "./rune.pl";

sub buf { join "\n", @{$_[0]->{lines}} }

sub inv_ok {
    my ($E, $name) = @_;
    ok(@{$E->{lines}} >= 1, "$name: lines non-empty");
    ok($E->{cy} >= 0 && $E->{cy} <= $#{$E->{lines}}, "$name: cy in range");
    my $len = length($E->{lines}[$E->{cy}]);
    ok($E->{cx} >= 0 && $E->{cx} <= $len, "$name: cx in range");
}

# --- Insert burst + undo ---
{
    my $E = Rune::Core::mk_state(lines => ['hello'], cx => 0, cy => 0);
    Rune::Core::enter_insert($E, 'before');

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'a');
    Rune::Core::undo_save($E);    # should NOT overwrite in insert burst
    Rune::Core::insert_char($E, 'b');
    Rune::Core::insert_char($E, 'c');

    is(buf($E), "abchello", "inserted abc at start");
    is_deeply([$E->{cx}, $E->{cy}], [3, 0], "cursor advanced");
    inv_ok($E, "after insert");

    ok(Rune::Core::undo_restore($E), "undo restore works");
    is(buf($E), "hello", "undo restored original");
    is_deeply([$E->{cx}, $E->{cy}], [0, 0], "cursor restored");
    is($E->{mode}, 'NORMAL', "undo returns to NORMAL");
    inv_ok($E, "after undo");
}

# --- Backspace merge ---
{
    my $E = Rune::Core::mk_state(lines => ['ab', 'cd'], cx => 0, cy => 1);
    Rune::Core::undo_save($E);
    Rune::Core::backspace($E);
    is(buf($E), "abcd", "backspace at bol merges lines");
    is_deeply([$E->{cy}, $E->{cx}], [0, 2], "cursor at merge point");
    inv_ok($E, "after merge");
}

# --- dd on only line (delete_line) ---
{
    my $E = Rune::Core::mk_state(lines => ['x'], cx => 0, cy => 0);
    Rune::Core::undo_save($E);
    Rune::Core::delete_line($E);
    is(buf($E), "", "buffer becomes single empty line");
    ok($E->{has_yank}, "line yanked");
    is($E->{yank_line}, "x", "yank contains deleted line");
    is_deeply([$E->{cy}, $E->{cx}], [0, 0], "cursor reset");
    inv_ok($E, "after delete only line");
}

# --- paste below ---
{
    my $E = Rune::Core::mk_state(lines => ['one', 'two'], cx => 0, cy => 0);
    Rune::Core::yank_line($E);    # yank "one"
    Rune::Core::undo_save($E);
    ok(Rune::Core::paste_lines_below($E), "paste succeeded");
    is(buf($E), "one\none\ntwo", "pasted yanked line below");
    is_deeply([$E->{cy}, $E->{cx}], [1, 0], "cursor moved to pasted line");
    inv_ok($E, "after paste");
}

# --- search across lines ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aa', 'bb target', 'cc'],
        cx    => 0,
        cy    => 0
    );
    Rune::Core::set_last_search($E, "target");
    ok(Rune::Core::search_next($E), "search_next found target");
    is_deeply([$E->{cy}, $E->{cx}], [1, 3], "cursor at match start");
    inv_ok($E, "after search");
}

# --- search_next wraps forward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'x foo', 'y', 'foo z'],
        cy    => 3,
        cx    => 0
    );
    Rune::Core::set_last_search($E, 'foo', 1);

    my $ok = Rune::Core::search_next($E);
    ok($ok, "search_next succeeded with wrap");
    is_deeply([$E->{cy}, $E->{cx}], [0, 0], "wrapped to first match");
}

# --- backward search on same line ---
{
    my $E = Rune::Core::mk_state(lines => ['alpha beta alpha'], cy => 0,
        cx => 15);

    my $ok = Rune::Core::search_backward_from($E, 'alpha',
        start_before_cursor => 1);
    ok($ok, "search_backward_from finds earlier match on same line");
    is_deeply([$E->{cy}, $E->{cx}], [0, 11],
        "cursor moves to previous match");
}

# --- backward search across lines ---
{
    my $E = Rune::Core::mk_state(
        lines => ['target here', 'middle', 'last target'],
        cy    => 2,
        cx    => 4
    );

    my $ok = Rune::Core::search_backward_from($E, 'target',
        start_before_cursor => 1);
    ok($ok, "search_backward_from crosses lines");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0], "cursor lands on previous-line match");
}

# --- search_next wraps backward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'x foo', 'y', 'foo z'],
        cy    => 0,
        cx    => 0
    );
    Rune::Core::set_last_search($E, 'foo', -1);

    my $ok = Rune::Core::search_next($E);
    ok($ok, "backward search_next succeeded with wrap");
    is_deeply([$E->{cy}, $E->{cx}], [3, 0], "wrapped backward to last match");
}

# --- word motions w/b ---
{
    my $E
      = Rune::Core::mk_state(lines => ['aa  bb_cc  dd'], cy => 0, cx => 0);
    ok(Rune::Core::move_word_fwd($E), "w moves");
    is_deeply([$E->{cy}, $E->{cx}], [0, 4], "to bb_cc");
    ok(Rune::Core::move_word_fwd($E), "w moves again");
    is_deeply([$E->{cy}, $E->{cx}], [0, 11], "to dd");
    ok(Rune::Core::move_word_back($E), "b moves back");
    is_deeply([$E->{cy}, $E->{cx}], [0, 4], "back to bb_cc");
}

{
    my $E = Rune::Core::mk_state(lines => ['aa', '  bb'], cy => 0, cx => 1);
    ok(Rune::Core::move_word_fwd($E), "w crosses line");
    is_deeply([$E->{cy}, $E->{cx}], [1, 2], "to bb");
    ok(Rune::Core::move_word_back($E), "b crosses line back");
    is_deeply([$E->{cy}, $E->{cx}], [0, 0], "to aa");
}

# --- 'A' appends at end-of-line and enters INSERT ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abc'],
        cx    => 0,
        cy    => 0,
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, 'A');
    is($E->{mode}, 'INSERT', "A enters INSERT mode");
    is($E->{cx},   3,        "A moves cursor to end of line");

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'X');
    is($E->{lines}[0], 'abcX', "insertion after A appends at EOL");
}

# --- 'I' prepends at beginning-of-line and enters INSERT ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abc'],
        cx    => 3,
        cy    => 0,
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, 'I');
    is($E->{mode}, 'INSERT', "I enters INSERT mode");
    is($E->{cx},   0,        "I moves cursor to beginning of line");

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'X');
    is($E->{lines}[0], 'Xabc', "insertion after I prepends at BOL");
}

# --- 'r' replaces character under cursor (vim-style) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abc'],
        cx    => 1,          # on 'b'
        cy    => 0,
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, 'r');    # enter replace-pending
    RUNE::handle_normal($E, 'X');    # replace under cursor with X

    is($E->{lines}[0], 'aXc',    "rX replaces char under cursor");
    is($E->{cx},       1,        "cursor stays in place after replace");
    is($E->{mode},     'NORMAL', "replace stays in NORMAL mode");
    ok(!defined $E->{pending}, "pending cleared after replacement");

    # undo should revert replacement
    RUNE::handle_normal($E, 'u');
    is($E->{lines}[0], 'abc', "u undoes replace");
}

# --- 'r' at EOL is a no-op (and should not warn/crash) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abc'],
        cx    => 3,          # one-past-end (EOL insert position)
        cy    => 0,
        mode  => 'NORMAL',
    );

    my @warn;
    local $SIG{__WARN__} = sub { push @warn, $_[0] };

    RUNE::handle_normal($E, 'r');
    RUNE::handle_normal($E, 'X');

    is($E->{lines}[0], 'abc', "rX at EOL leaves line unchanged");
    is($E->{cx},       3,     "cursor unchanged at EOL");
    is_deeply(\@warn, [], "no warnings when replacing at EOL");

    like(($E->{status_msg} // ''), qr/eol/i, "sets status indicating EOL");
}

# --- region mark: bounds + normalization ---
{
    my $E
      = Rune::Core::mk_state(lines => ['abcde', 'fghij'], cy => 0, cx => 0,);

    # Mark region from (0,2) to (1,3)
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 1, cx => 3};

    my ($sy, $sx, $ey, $ex) = Rune::Core::region_bounds($E);
    is_deeply(
        [$sy, $sx, $ey, $ex],
        [0,   2,   1,   3],
        "region_bounds returns anchor->point"
    );

    # Now reverse anchor/point; bounds should normalize
    $E->{region_anchor} = {cy => 1, cx => 3};
    $E->{region_point}  = {cy => 0, cx => 2};

    ($sy, $sx, $ey, $ex) = Rune::Core::region_bounds($E);
    is_deeply(
        [$sy, $sx, $ey, $ex],
        [0,   2,   1,   3],
        "region_bounds normalizes reversed endpoints"
    );

    Rune::Core::clear_region($E);
    ok(!$E->{region_active}, "clear_region clears region_active");
    ok(!defined $E->{region_anchor} && !defined $E->{region_point},
        "clear_region clears endpoints");
}

# --- region mark + delete (multi-line, charwise) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abcde', 'fghij', 'klm'],
        cy    => 0,
        cx    => 0,
    );

    # Select from (0,2) up to (1,3) [end is exclusive]
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 1, cx => 3};

    ok(Rune::Core::delete_region($E), "delete_region succeeds");

    # delete_region yanks first, then deletes, then merges
    is($E->{yank_kind}, 'char',     "delete_region yanks as char");
    is($E->{yank_text}, "cde\nfgh", "delete_region yanked expected text");
    ok($E->{has_yank}, "has_yank set");

    is_deeply($E->{lines}, ['abij', 'klm'],
        "region deleted and lines merged");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 2], "cursor moved to start of deleted region");
    ok($E->{dirty}, "dirty set");

    ok(!$E->{region_active}, "region cleared after delete_region");
}

# --- region mark + yank (multi-line, charwise) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abcde', 'fghij', 'klm'],
        cy    => 0,
        cx    => 0,
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 1, cx => 3};

    ok(Rune::Core::yank_region($E), "yank_region succeeds");
    is($E->{yank_kind}, 'char',     "yank_region sets yank_kind=char");
    is($E->{yank_text}, "cde\nfgh", "yank_region yanks expected text");
    ok($E->{has_yank}, "has_yank set");

    # yank_region should not mutate the buffer
    is_deeply(
        $E->{lines},
        ['abcde', 'fghij', 'klm'],
        "yank_region does not change lines"
    );

    # yank_region does not clear region (UI typically clears after y)
    ok($E->{region_active}, "region still active after yank_region");
}

# --- region_text extracts same-line, multi-line, and reversed regions ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abcde', 'fghij', 'klmno'],
        cy    => 0,
        cx    => 0,
    );

    is(Rune::Core::region_text($E),
        undef, "region_text returns undef with no active region");

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 1};
    $E->{region_point}  = {cy => 0, cx => 4};
    is(Rune::Core::region_text($E),
        'bcd', "region_text extracts same-line text");

    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 2, cx => 3};
    is(Rune::Core::region_text($E),
        "cde\nfghij\nklm", "region_text extracts multi-line text");

    $E->{region_anchor} = {cy => 2, cx => 3};
    $E->{region_point}  = {cy => 0, cx => 2};
    is(Rune::Core::region_text($E),
        "cde\nfghij\nklm", "region_text normalizes reversed endpoints");
}

# --- line_text returns the current line ---
{
    my $E
      = Rune::Core::mk_state(lines => ['first', 'second'], cy => 1, cx => 3,);

    is(Rune::Core::line_text($E),
        'second', "line_text returns the current line");
}

# --- multi-level undo ---
{
    my $E = Rune::Core::mk_state(lines => [''], cy => 0, cx => 0,
        mode => 'NORMAL');

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'a');
    is($E->{lines}[0], 'a', "after edit 1");

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'b');
    is($E->{lines}[0], 'ab', "after edit 2");

    ok(Rune::Core::undo_restore($E), "undo step 2");
    is($E->{lines}[0], 'a', "back to step 1");

    ok(Rune::Core::undo_restore($E), "undo step 1");
    is($E->{lines}[0], '', "back to original");

    ok(!Rune::Core::undo_restore($E), "no more undo");
}

# --- multi-level undo: deeper stack unwind ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Build 5 undo points, each adds one char
    for my $ch (qw/a b c d e/) {
        Rune::Core::undo_save($E);
        Rune::Core::insert_char($E, $ch);
    }
    is($E->{lines}[0], 'abcde', "built up abcde");

    # Unwind fully
    ok(Rune::Core::undo_restore($E), "undo 1");
    is($E->{lines}[0], 'abcd', "after undo 1");
    ok(Rune::Core::undo_restore($E), "undo 2");
    is($E->{lines}[0], 'abc', "after undo 2");
    ok(Rune::Core::undo_restore($E), "undo 3");
    is($E->{lines}[0], 'ab', "after undo 3");
    ok(Rune::Core::undo_restore($E), "undo 4");
    is($E->{lines}[0], 'a', "after undo 4");
    ok(Rune::Core::undo_restore($E), "undo 5");
    is($E->{lines}[0], '', "after undo 5");

    ok(!Rune::Core::undo_restore($E), "no more undo at bottom");
}

# --- redo restores the most recently undone change ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'a');
    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'b');

    ok(Rune::Core::undo_restore($E), "undo before redo");
    is($E->{lines}[0], 'a', "undo moved back one step");

    ok(Rune::Core::redo_restore($E), "redo restores undone change");
    is($E->{lines}[0], 'ab', "redo returns to edited state");
    ok(!Rune::Core::redo_restore($E),
        "no extra redo once redo stack is empty");

    ok(Rune::Core::undo_restore($E), "undo still works after redo");
    is($E->{lines}[0], 'a', "undo after redo returns to prior state");
}

# --- handle_normal reports undo/redo history position ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    for my $ch (qw(a b c d e f)) {
        Rune::Core::undo_save($E);
        Rune::Core::insert_char($E, $ch);
    }

    RUNE::handle_normal($E, 'u');
    is($E->{status_msg}, 'undo 1/6', "u reports first undone step");
    is($E->{lines}[0],   'abcde',    "u undoes one step");

    RUNE::handle_normal($E, 'u');
    is($E->{status_msg}, 'undo 2/6', "second u reports second undone step");
    is($E->{lines}[0],   'abcd',     "second u undoes next step");

    RUNE::handle_normal($E, '<C-R>');
    is($E->{status_msg}, 'redo 1/6', "redo reports one step still undone");
    is($E->{lines}[0],   'abcde',    "redo reapplies one step");

    RUNE::handle_normal($E, '<C-R>');
    is($E->{status_msg}, 'redo 0/6', "redo reports fully replayed history");
    is($E->{lines}[0],   'abcdef',   "redo restores latest state");
}

# --- Ctrl-E sends current line to configured REPL ---
{
    my $E = Rune::Core::mk_state(
        lines    => ['first', 'second'],
        cy       => 1,
        cx       => 3,
        mode     => 'NORMAL',
        repl_cmd => 'perl -de0',
    );

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::repl_send_text = sub {
        my ($E, $text) = @_;
        $text .= "\n" if $text !~ /\n\z/;
        $E->{repl_last_sent} = $text;
        return 1;
    };

    RUNE::handle_normal($E, '<C-E>');

    is($E->{repl_last_sent}, "second\n",
        "Ctrl-E sends current line with trailing newline");
    is($E->{status_msg}, 'sent to REPL', "Ctrl-E reports successful send");
    ok(!$E->{dirty}, "Ctrl-E does not dirty the buffer");
    is_deeply($E->{undo_stack}, [], "Ctrl-E does not push undo state");
}

# --- Ctrl-E sends active region and clears it ---
{
    my $E = Rune::Core::mk_state(
        lines    => ['abcde', 'fghij'],
        cy       => 1,
        cx       => 3,
        mode     => 'NORMAL',
        repl_cmd => 'perl -de0',
    );
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 1, cx => 3};

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::repl_send_text = sub {
        my ($E, $text) = @_;
        $text .= "\n" if $text !~ /\n\z/;
        $E->{repl_last_sent} = $text;
        return 1;
    };

    RUNE::handle_normal($E, '<C-E>');

    is($E->{repl_last_sent}, "cde\nfgh\n",
        "Ctrl-E sends active region with trailing newline");
    ok(!$E->{region_active}, "Ctrl-E clears region after successful send");
    is_deeply(
        $E->{lines},
        ['abcde', 'fghij'],
        "Ctrl-E leaves buffer text unchanged"
    );
    ok(!$E->{dirty}, "Ctrl-E region send does not dirty the buffer");
}

# --- Ctrl-E reports missing REPL configuration ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, '<C-E>');

    is(
        $E->{status_msg},
        'no REPL configured',
        "Ctrl-E reports missing REPL command"
    );
    ok(!exists $E->{repl_last_sent},
        "Ctrl-E does not send without a configured REPL");
    is_deeply($E->{lines}, ['hello'],
        "Ctrl-E without REPL leaves buffer unchanged");
}

# --- PTY REPL transport sends text and captures output ---
SKIP: {
    skip "IO::Pty not installed", 2 if !eval { require IO::Pty; 1 };

    my $cmd = "$^X -e '\$|=1; while (<STDIN>) { print \"out:\$_\" }'";
    my $E   = Rune::Core::mk_state(
        lines    => ['abc'],
        cy       => 0,
        cx       => 0,
        mode     => 'NORMAL',
        repl_cmd => $cmd,
    );

    ok(RUNE::repl_send_text($E, 'abc'), "repl_send_text writes through PTY");

    my $text = '';
    for (1 .. 20) {
        RUNE::repl_poll($E);
        $text = join "\n", @{$E->{repl_transcript} || []};
        last if $text =~ /out:abc/;
        select undef, undef, undef, 0.05;
    }

    like($text, qr/out:abc/, "PTY REPL output is captured");
    RUNE::repl_shutdown($E);
}

# --- 'U' undoes all undoable steps and reports full history position ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    for my $ch (qw(a b c d e f g)) {
        Rune::Core::undo_save($E);
        Rune::Core::insert_char($E, $ch);
    }

    RUNE::handle_normal($E, 'U');
    is($E->{status_msg}, 'undo 7/7', "U reports all undoable steps undone");
    is($E->{lines}[0],   '',         "U restores original buffer state");

    RUNE::handle_normal($E, '<C-R>');
    is($E->{status_msg}, 'redo 6/7',
        "redo after U reports remaining undone steps");
    is($E->{lines}[0], 'a', "redo after U reapplies the latest undone step");
}

# --- redo after insert burst restores the whole burst ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'INSERT',
    );

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'a');
    Rune::Core::undo_save($E);    # ignored during burst
    Rune::Core::insert_char($E, 'b');
    Rune::Core::leave_insert($E);

    ok(Rune::Core::undo_restore($E), "undo restores pre-burst state");
    is($E->{lines}[0], '', "burst undone in one step");

    ok(Rune::Core::redo_restore($E), "redo restores insert burst");
    is($E->{lines}[0], 'ab', "redo reapplies full burst");
}

# --- redo is cleared by a fresh edit after undo ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'a');
    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'b');

    ok(Rune::Core::undo_restore($E), "undo creates redo history");
    is($E->{lines}[0], 'a', "back at single-char state");

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'X');
    is($E->{lines}[0], 'aX', "fresh edit changes the buffer");

    ok(!Rune::Core::redo_restore($E), "redo is cleared by fresh edit");
    is($E->{lines}[0], 'aX', "redo failure leaves buffer unchanged");
}

# --- multi-level undo: cursor + multi-line restoration ---
{
    my $E = Rune::Core::mk_state(
        lines => ['one', 'two', 'three'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Step 1: move cursor and delete a char
    $E->{cy} = 1;
    $E->{cx} = 1;
    Rune::Core::clamp_cursor($E);
    Rune::Core::undo_save($E);
    Rune::Core::delete_char_under($E);    # "two" -> "to"
    is_deeply(
        [$E->{lines}[1], $E->{cy}, $E->{cx}],
        ['to',           1,        1],
        "after step 1"
    );

    # Step 2: delete line 0
    $E->{cy} = 0;
    $E->{cx} = 0;
    Rune::Core::clamp_cursor($E);
    Rune::Core::undo_save($E);
    Rune::Core::delete_line($E);          # remove "one"
    is_deeply($E->{lines}, ['to', 'three'], "after step 2");

    # Step 3: paste below (linewise) twice to grow buffer
    $E->{cy} = 0;
    $E->{cx} = 0;
    Rune::Core::clamp_cursor($E);
    Rune::Core::undo_save($E);
    Rune::Core::paste_lines_below($E, 2);
    ok(@{$E->{lines}} >= 2, "after step 3 buffer grew");

    # Undo step 3
    ok(Rune::Core::undo_restore($E), "undo step 3");
    is_deeply($E->{lines}, ['to', 'three'], "restored after undo 3");

    # Undo step 2
    ok(Rune::Core::undo_restore($E), "undo step 2");
    is_deeply($E->{lines}, ['one', 'to', 'three'], "restored after undo 2");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0], "cursor restored to step-2 snapshot");

    # Undo step 1
    ok(Rune::Core::undo_restore($E), "undo step 1");
    is_deeply($E->{lines}, ['one', 'two', 'three'],
        "restored original lines");
    is_deeply([$E->{cy}, $E->{cx}],
        [1, 1], "cursor restored to step-1 snapshot");
}

# --- undo coalescing: insert burst is one undo step ---
{
    my $E = Rune::Core::mk_state(
        lines => [''],
        cy    => 0,
        cx    => 0,
        mode  => 'INSERT',
    );

    Rune::Core::undo_save($E);
    Rune::Core::insert_char($E, 'a');
    Rune::Core::undo_save($E);    # should be ignored (still in burst)
    Rune::Core::insert_char($E, 'b');
    Rune::Core::undo_save($E);    # ignored
    Rune::Core::insert_char($E, 'c');

    is($E->{lines}[0], 'abc', "typed abc in one insert burst");

    ok(Rune::Core::undo_restore($E), "undo restores burst");
    is($E->{lines}[0], '', "burst undone in one step");

    ok(!Rune::Core::undo_restore($E), "no extra undo entries from burst");
}

# --- mark 'm' pushes jumpstack (for C-x C-x region anchor) ---
{
    my $E = Rune::Core::mk_state(
        lines  => ['aaa', 'bbb', 'ccc'],
        cy     => 1,
        cx     => 2,
        top    => 0,
        left   => 0,
        want_x => 2,
        mode   => 'NORMAL',
    );

    # Ensure clean start
    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    RUNE::handle_normal($E, 'm');

    is(scalar @{$E->{jumpstack}}, 1, "m pushes one entry onto jumpstack");
    is_deeply(
        $E->{jumpstack}[0],
        {cy => 1, cx => 2, top => 0, left => 0, want_x => 2},
        "jumpstack entry matches current position"
    );
    is_deeply(
        $E->{last_jump},
        {cy => 1, cx => 2},
        "last_jump set to current position"
    );

    is_deeply([$E->{cy}, $E->{cx}], [1, 2], "cursor unchanged by mark");
}

# --- horizontal scrolling: ensure_cursor_visible maintains left viewport ---
{
    my $E = Rune::Core::mk_state(
        lines => ['0123456789ABCDEFGHIJ'],
        cy    => 0,
        cx    => 0,
        top   => 0,
        left  => 0,
        mode  => 'NORMAL',
    );

    # Pretend we have a narrow terminal.
    $E->{cols} = 10;    # text width becomes (cols-1)=9
    $E->{rows} = 5;

    Rune::Core::ensure_cursor_visible($E);
    is($E->{left}, 0, "left stays 0 at cx=0");

    $E->{cx} = 8;
    Rune::Core::ensure_cursor_visible($E);
    is($E->{left}, 0, "left stays 0 when cursor still fits (cx=8)");

    $E->{cx} = 9;
    Rune::Core::ensure_cursor_visible($E);
    is($E->{left}, 1, "left scrolls right when cursor hits edge (cx=9)");

    $E->{cx} = 15;
    Rune::Core::ensure_cursor_visible($E);
    is($E->{left}, 7, "left scrolls to keep cursor visible (cx=15)");

    $E->{cx} = 6;
    Rune::Core::ensure_cursor_visible($E);
    is($E->{left}, 6, "left scrolls back when cursor moves left of viewport");

    $E->{cx} = 0;
    Rune::Core::ensure_cursor_visible($E);
    is($E->{left}, 0, "left returns to 0 when cursor returns to start");
}

# --- undo restores left (horizontal scroll position) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['0123456789ABCDEFGHIJ'],
        cy    => 0,
        cx    => 15,
        top   => 0,
        left  => 7,
        mode  => 'NORMAL',
    );
    $E->{cols} = 10;
    $E->{rows} = 5;

    Rune::Core::undo_save($E);

    # Move somewhere else and force a different left.
    $E->{cx} = 3;
    Rune::Core::ensure_cursor_visible($E);
    is_deeply([$E->{cx}, $E->{left}], [3, 3], "moved left viewport");

    ok(Rune::Core::undo_restore($E), "undo_restore works");
    is_deeply([$E->{cx}, $E->{left}], [15, 7], "undo restores cx and left");
}

# --- jump_back restores left (horizontal scroll position) ---
{
    my $E = Rune::Core::mk_state(
        lines  => ['0123456789ABCDEFGHIJ'],
        cy     => 0,
        cx     => 15,
        top    => 0,
        left   => 7,
        want_x => 15,
        mode   => 'NORMAL',
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    Rune::Core::push_jump($E);

    $E->{cx}   = 0;
    $E->{left} = 0;

    ok(Rune::Core::jump_back($E), "jump_back works");
    is_deeply(
        [$E->{cy}, $E->{cx}, $E->{left}],
        [0,        15,       7],
        "jump_back restores cy/cx/left"
    );
}

# --- render does not warn when left > length(shorter visible line) ---
# Fails with naive horizontal slice:
#   substr($line, $left, ...)  # warns "substr outside of string" when $left > length($line)
{
    my $E = Rune::Core::mk_state(
        lines => ['0123456789ABCDEFGHIJ', 'x'],
        cy    => 0,
        cx    => 20,                              # far right on the long line
        top   => 0,
        left  => 0,
        mode  => 'NORMAL',
    );

    # Narrow terminal so ensure_cursor_visible sets left > 0.
    $E->{cols} = 10;    # text width => 9 (matches render's (cols-1) behavior)
    $E->{rows} = 4;     # renders 3 text rows, so the short line is visible

    Rune::Core::ensure_cursor_visible($E);
    ok($E->{left} > 0, "precondition: left is non-zero");

    my @warn;
    local $SIG{__WARN__} = sub { push @warn, $_[0] };

    # Avoid depending on the real TTY size during tests.
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_update_size = sub { };

    # Silence render's ANSI output.
    local *STDOUT;
    open STDOUT, '>', \my $junk or die "open STDOUT: $!";

    RUNE::render($E);

    is_deeply(\@warn, [],
        "render emits no warnings when scrolled past shorter lines");
}

# --- REPL transcript normalizes output and trims old lines ---
{
    my $E = Rune::Core::mk_state(lines => ['hello']);
    $E->{repl_max_lines} = 3;

    RUNE::repl_append($E, "one\r\ntwo\e[31m!\e[0m\nthree\nfour");

    is_deeply(
        $E->{repl_transcript},
        ['two!', 'three', 'four'],
        "repl_append normalizes, strips ANSI, and trims transcript lines"
    );
}

# --- render reserves rows for visible REPL pane ---
{
    my $E = Rune::Core::mk_state(
        lines    => [qw(one two three four five six)],
        cy       => 5,
        cx       => 0,
        rows     => 10,
        cols     => 40,
        repl_cmd => 'perl -de0',
    );
    $E->{repl_visible}    = 1;
    $E->{repl_running}    = 1;
    $E->{repl_transcript} = ['alpha', 'beta'];

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_update_size = sub { };

    local *STDOUT;
    open STDOUT, '>', \my $out or die "open STDOUT: $!";

    RUNE::render($E);

    is($E->{reserved_rows}, 3,
        "render reserves about one third of the screen for REPL pane");
    like($out, qr/REPL: perl -de0/, "render includes REPL pane header");
    like($out, qr/alpha/,           "render includes transcript content");
}

# --- REPL pane height scales with the terminal ---
{
    my $E = Rune::Core::mk_state(lines => ['hello'], rows => 24);
    $E->{repl_visible} = 1;

    is(RUNE::repl_pane_height($E),
        8, "REPL pane occupies one third of a standard terminal");

    $E->{rows} = 5;
    is(RUNE::repl_pane_height($E),
        2, "REPL pane retains a transcript row in a small terminal");
}

# --- status line shows queued-file hint ---
{
    my $E = Rune::Core::mk_state(
        lines       => ['hello'],
        filename    => 'two.txt',
        cy          => 0,
        cx          => 0,
        cols        => 120,
        queue_index => 1,
        queue_total => 3,
    );

    local *STDOUT;
    open STDOUT, '>', \my $out or die "open STDOUT: $!";

    RUNE::render_status($E);

    like(
        $out,
        qr/--NORMAL-- \[2\/3\] two\.txt/,
        "status line shows queued-file hint"
    );
}

# --- status line omits queue hint for single-file state ---
{
    my $E = Rune::Core::mk_state(
        lines    => ['hello'],
        filename => 'one.txt',
        cy       => 0,
        cx       => 0,
        cols     => 120,
    );

    local *STDOUT;
    open STDOUT, '>', \my $out or die "open STDOUT: $!";

    RUNE::render_status($E);

    unlike($out, qr/\[\d+\/\d+\]/,
        "status line omits queue hint when not in a queue");
}

# --- 'J' joins current line with the line below ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello', 'world'],
        cy    => 0,
        cx    => 2,
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::join_line($E);

    is($E->{lines}[0],        'hello world', "J joins lines with a space");
    is(scalar @{$E->{lines}}, 1,             "J reduces line count by one");
    is($E->{cx}, 5, "cursor moves to join point (end of first line)");
    is($E->{cy}, 0, "cursor stays on same line");
    ok($E->{dirty}, "dirty flag set after J");
    inv_ok($E, "after J");
}

# --- 'J' on last line is a no-op ---
{
    my $E = Rune::Core::mk_state(
        lines => ['only line'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    my $ok = Rune::Core::join_line($E);
    ok(!$ok, "J on last line returns false");
    is($E->{lines}[0],        'only line', "line unchanged when J is no-op");
    is(scalar @{$E->{lines}}, 1,           "line count unchanged");
}

# --- 'J' strips leading whitespace from the joined line ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', '   bar'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::join_line($E);

    is($E->{lines}[0], 'foo bar',
        "J strips leading whitespace from second line");
}

# --- 'J' via handle_normal ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aaa', 'bbb'],
        cy    => 0,
        cx    => 1,
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, 'J');

    is($E->{lines}[0], 'aaa bbb', "J command via handle_normal works");
    is($E->{mode},     'NORMAL',  "J stays in NORMAL mode");
}

# --- 'yy' then 'p' pastes the yanked line, not a previous region yank ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aaa', 'bbb', 'ccc'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # First, do a region yank to set yank_kind='char' and yank_text
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 2};
    Rune::Core::yank_region($E);
    Rune::Core::clear_region($E);

    is($E->{yank_kind}, 'char',
        "precondition: region yank set yank_kind to char");
    is($E->{yank_text}, 'aa', "precondition: region yank captured 'aa'");

    # Now yank line 1 ('bbb') with yy
    $E->{cy} = 1;
    Rune::Core::yank_line($E);

    # Paste with p - should paste 'bbb', not 'aa'
    $E->{cy} = 2;    # on 'ccc'
    Rune::Core::undo_save($E);
    Rune::Core::paste_lines_below($E);

    is_deeply(
        $E->{lines},
        ['aaa', 'bbb', 'ccc', 'bbb'],
        "p after yy pastes the yanked line, not the previous region yank"
    );
}

# --- '!' runs shell command on region, replaces region with output ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aaa', 'ccc', 'bbb', 'ddd'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select lines 1-2 (the "ccc\nbbb" part) as a region
    # We'll select from start of line 1 to end of line 2
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 1, cx => 0};
    $E->{region_point}  = {cy => 3, cx => 0};    # up to (not including) 'ddd'

    Rune::Core::undo_save($E);
    my $ok = Rune::Core::shell_on_region($E, 'sort');

    ok($ok, "shell_on_region returns true on success");
    is_deeply(
        $E->{lines},
        ['aaa', 'bbb', 'ccc', 'ddd'],
        "region replaced with sorted output"
    );
    ok($E->{dirty},          "dirty flag set after shell_on_region");
    ok(!$E->{region_active}, "region cleared after shell_on_region");

    # Undo should restore original
    ok(Rune::Core::undo_restore($E), "undo works after shell_on_region");
    is_deeply(
        $E->{lines},
        ['aaa', 'ccc', 'bbb', 'ddd'],
        "undo restores original text"
    );
}

# --- '!' with no region active is a no-op ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    my $ok = Rune::Core::shell_on_region($E, 'sort');

    ok(!$ok, "shell_on_region returns false when no region active");
    is_deeply($E->{lines}, ['hello'], "buffer unchanged when no region");
}

# --- '!' replaces with stderr on command failure (and undo works) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aaa', 'bbb', 'ccc'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select line 1
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 1, cx => 0};
    $E->{region_point}  = {cy => 2, cx => 0};

    Rune::Core::undo_save($E);
    my $ok
      = Rune::Core::shell_on_region($E, 'sh -c "echo error >&2; exit 1"');

    ok($ok,
        "shell_on_region returns true even on command failure (we replaced with stderr)"
    );
    like($E->{lines}[1], qr/error/, "stderr output appears in buffer");

    # Undo should restore
    ok(Rune::Core::undo_restore($E), "undo works after failed command");
    is_deeply(
        $E->{lines},
        ['aaa', 'bbb', 'ccc'],
        "undo restores original after stderr replacement"
    );
}

# --- '!' via handle_normal with region active ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select "hello" (chars 0-5)
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 5};

    # Mock prompt to return our command
    no warnings 'redefine';
    local *RUNE::prompt = sub { return 'tr a-z A-Z' };

    RUNE::handle_normal($E, '!');

    is($E->{lines}[0], 'HELLO world',
        "! command via handle_normal transforms region");
    ok(!$E->{region_active}, "region cleared after ! command");
}

# --- '!' on single-line partial region ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select just "world" (chars 6-11)
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 6};
    $E->{region_point}  = {cy => 0, cx => 11};

    Rune::Core::undo_save($E);
    Rune::Core::shell_on_region($E, 'tr a-z A-Z');

    is($E->{lines}[0], 'hello WORLD', "partial line region transformed");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 6], "cursor at start of replaced region");
}

# --- '!' region spans multiple lines, output is single line ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aaa', 'bbb', 'ccc', 'ddd'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select from middle of line 1 to middle of line 2
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 1, cx => 1};    # after first 'b'
    $E->{region_point}  = {cy => 2, cx => 2};    # after first two 'c's

    Rune::Core::undo_save($E);

    # wc -c counts characters; "bb\ncc" = 5 chars (including newline)
    Rune::Core::shell_on_region($E, 'wc -c | tr -d " \n"');

    # Original: 'aaa', 'bbb', 'ccc', 'ddd'
    # Region "bb\ncc" (5 chars) replaced with "5"
    # Result: 'aaa', 'b5c', 'ddd'
    is_deeply(
        $E->{lines},
        ['aaa', 'b5c', 'ddd'],
        "multi-line region collapsed to single line"
    );
}

# --- '!' region is single line, output is multiple lines ---
{
    my $E = Rune::Core::mk_state(
        lines => ['one:two:three'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select entire line content
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 13};

    Rune::Core::undo_save($E);
    Rune::Core::shell_on_region($E, 'tr ":" "\n"');

    # "one:two:three" becomes "one\ntwo\nthree"
    is_deeply(
        $E->{lines},
        ['one', 'two', 'three'],
        "single line expanded to multiple lines"
    );
}

# --- '!' with empty region (anchor == point) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 0, cx => 2};    # same as anchor

    Rune::Core::undo_save($E);

    # echo adds a newline to empty input
    Rune::Core::shell_on_region($E, 'cat');

    is($E->{lines}[0], 'hello',
        "empty region with cat leaves buffer unchanged");
}

# --- '!' output contains trailing newline (kept verbatim) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['XXX'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 3};

    Rune::Core::undo_save($E);

    # echo outputs "hi\n"
    Rune::Core::shell_on_region($E, 'echo hi');

    # "XXX" replaced with "hi\n", which splits into ['hi', '']
    is_deeply(
        $E->{lines},
        ['hi', ''],
        "trailing newline from command preserved as empty line"
    );
}

# --- '!' with reversed region (point before anchor) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abcdef'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Point is before anchor (user selected backwards)
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 5};
    $E->{region_point}  = {cy => 0, cx => 2};

    Rune::Core::undo_save($E);
    Rune::Core::shell_on_region($E, 'tr a-z A-Z');

    # Should normalize and transform "cde" -> "CDE"
    is($E->{lines}[0], 'abCDEf', "reversed region handled correctly");
}

# --- '!' command produces no output (region deleted) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aaa', 'DELETE ME', 'bbb'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 1, cx => 0};
    $E->{region_point}  = {cy => 2, cx => 0};

    Rune::Core::undo_save($E);

    # Command that produces no output
    Rune::Core::shell_on_region($E, 'true');

    is_deeply($E->{lines}, ['aaa', 'bbb'], "empty output deletes region");

    ok(Rune::Core::undo_restore($E), "can undo empty output replacement");
    is_deeply(
        $E->{lines},
        ['aaa', 'DELETE ME', 'bbb'],
        "undo restores deleted region"
    );
}

# --- '!' on region spanning entire buffer ---
{
    my $E = Rune::Core::mk_state(
        lines => ['cherry', 'apple', 'banana'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 2, cx => 6};    # end of "banana"

    Rune::Core::undo_save($E);
    Rune::Core::shell_on_region($E, 'sort');

# "cherry\napple\nbanana" sorted = "apple\nbanana\ncherry\n" (sort adds trailing newline)
    is_deeply(
        $E->{lines},
        ['apple', 'banana', 'cherry', ''],
        "entire buffer sorted via region (trailing newline preserved)"
    );
    inv_ok($E, "after whole-buffer shell command");
}

# --- '!' with command that doesn't exist ---
{
    my $E = Rune::Core::mk_state(
        lines => ['keep me'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 7};

    Rune::Core::undo_save($E);
    my $ok = Rune::Core::shell_on_region($E, 'nonexistent_command_12345');

# Should still return true (we replace with stderr), but buffer gets error message
    ok($ok, "shell_on_region returns true even for nonexistent command");

    # Undo should restore
    ok(Rune::Core::undo_restore($E), "can undo after bad command");
    is($E->{lines}[0], 'keep me', "undo restores original after bad command");
}

# --- '!' region at end of buffer (edge case for bounds) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['first', 'last'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 1, cx => 0};
    $E->{region_point}  = {cy => 1, cx => 4};    # "last"

    Rune::Core::undo_save($E);
    Rune::Core::shell_on_region($E, 'tr a-z A-Z');

    is_deeply($E->{lines}, ['first', 'LAST'],
        "region at end of buffer works");
    inv_ok($E, "after shell command at buffer end");
}

# --- '%' replaces all instances in region ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo bar foo', 'baz foo qux', 'foo end'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select entire buffer
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 2, cx => 7};

    my $count = Rune::Core::replace_in_region($E, 'foo', 'XXX');

    is($count, 4, "replace_in_region returns count of replacements");
    is_deeply(
        $E->{lines},
        ['XXX bar XXX', 'baz XXX qux', 'XXX end'],
        "all instances of 'foo' replaced with 'XXX'"
    );
    ok($E->{dirty},          "dirty flag set after replace");
    ok(!$E->{region_active}, "region cleared after replace");
}

# --- '%' undo is granular (one undo per replacement) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aa bb aa'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 8};

    my $count = Rune::Core::replace_in_region($E, 'aa', 'ZZ');

    is($count,         2,          "two replacements made");
    is($E->{lines}[0], 'ZZ bb ZZ', "both 'aa' replaced with 'ZZ'");

    # Undo first replacement (the last one that was made)
    ok(Rune::Core::undo_restore($E), "undo 1 works");
    is($E->{lines}[0], 'ZZ bb aa', "first undo restores last replacement");

    # Undo second replacement
    ok(Rune::Core::undo_restore($E), "undo 2 works");
    is($E->{lines}[0], 'aa bb aa', "second undo restores original");
}

# --- '%' with no matches returns 0, buffer unchanged ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 11};

    my $count = Rune::Core::replace_in_region($E, 'xyz', 'ZZZ');

    is($count,         0, "replace_in_region returns 0 when no matches");
    is($E->{lines}[0], 'hello world', "buffer unchanged when no matches");
}

# --- '%' with no region active returns 0 ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo foo'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    my $count = Rune::Core::replace_in_region($E, 'foo', 'bar');

    is($count, 0, "replace_in_region returns 0 when no region active");
    is($E->{lines}[0], 'foo foo', "buffer unchanged when no region");
}

# --- '%' only replaces within region bounds ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'foo', 'foo', 'foo'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select only lines 1 and 2 (middle two)
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 1, cx => 0};
    $E->{region_point}  = {cy => 3, cx => 0}; # up to but not including line 3

    my $count = Rune::Core::replace_in_region($E, 'foo', 'bar');

    is($count, 2, "only matches within region replaced");
    is_deeply(
        $E->{lines},
        ['foo', 'bar', 'bar', 'foo'],
        "foo outside region unchanged"
    );
}

# --- '%' partial line region only replaces within bounds ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aa-aa-aa-aa'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # Select only middle portion: "-aa-aa-" (chars 2-9)
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 2};
    $E->{region_point}  = {cy => 0, cx => 9};

    my $count = Rune::Core::replace_in_region($E, 'aa', 'XX');

    is($count,         2, "only matches within partial region replaced");
    is($E->{lines}[0], 'aa-XX-XX-aa', "aa outside region bounds unchanged");
}

# --- '%' with empty search string returns 0 ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 5};

    my $count = Rune::Core::replace_in_region($E, '', 'X');

    is($count,         0,       "empty search string returns 0");
    is($E->{lines}[0], 'hello', "buffer unchanged with empty search");
}

# --- '%' replacement string can be empty (deletion) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo-bar-foo'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 11};

    my $count = Rune::Core::replace_in_region($E, '-', '');

    is($count,         2,           "replacement with empty string works");
    is($E->{lines}[0], 'foobarfoo', "dashes deleted");
}

# --- '%' replacement string can be longer than search ---
{
    my $E = Rune::Core::mk_state(
        lines => ['a b a'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 5};

    my $count = Rune::Core::replace_in_region($E, 'a', 'AAAA');

    is($count,         2,             "longer replacement works");
    is($E->{lines}[0], 'AAAA b AAAA', "short string replaced with longer");
}

# --- '%' via handle_normal ---
{
    my $E = Rune::Core::mk_state(
        lines => ['cat and cat'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 11};

    # Mock prompt to return search and replace strings
    my @prompt_responses = ('cat', 'dog');
    no warnings 'redefine';
    local *RUNE::prompt = sub { shift @prompt_responses };

    RUNE::handle_normal($E, '%');

    is($E->{lines}[0], 'dog and dog', "% command via handle_normal works");
    ok(!$E->{region_active}, "region cleared after % command");
}

# --- '%' multi-line region with matches on multiple lines ---
{
    my $E = Rune::Core::mk_state(
        lines => ['the cat sat', 'on the mat', 'the end'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 2, cx => 7};

    my $count = Rune::Core::replace_in_region($E, 'the', 'a');

    is($count, 3, "three replacements across multiple lines");
    is_deeply(
        $E->{lines},
        ['a cat sat', 'on a mat', 'a end'],
        "all 'the' replaced with 'a' across lines"
    );

    # Undo all three, one at a time
    ok(Rune::Core::undo_restore($E), "undo 1");
    is($E->{lines}[2], 'the end', "last replacement undone");

    ok(Rune::Core::undo_restore($E), "undo 2");
    is($E->{lines}[1], 'on the mat', "second replacement undone");

    ok(Rune::Core::undo_restore($E), "undo 3");
    is($E->{lines}[0], 'the cat sat',
        "first replacement undone - back to original");
}

# --- '%' stores replace-hit locations for review ---
{
    my $E = Rune::Core::mk_state(
        lines => ['a b a'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 5};

    my $count = Rune::Core::replace_in_region($E, 'a', 'AAAA');

    is($count, 2, "replace_in_region still replaces both matches");
    is_deeply(
        $E->{last_replace_hits},
        [{cy => 0, cx => 0}, {cy => 0, cx => 7}],
        "replace_in_region stores final hit positions in forward order"
    );
    ok(!defined $E->{last_replace_nav},
        "replace-hit navigator index resets after replace");
}

# --- replace-hit navigation walks stored hits and wraps ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo x foo', 'foo'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 1, cx => 3};

    my $count = Rune::Core::replace_in_region($E, 'foo', 'bar');

    is($count, 3, "setup replace creates three review hits");

    my $ok = Rune::Core::goto_replace_hit($E, 1);
    is($ok, 1, "first forward replace-hit navigation succeeds");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0], "first forward navigation lands on first replaced site");

    $ok = Rune::Core::goto_replace_hit($E, 1);
    is($ok, 1, "second forward replace-hit navigation succeeds");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 6], "second forward navigation lands on next replaced site");

    $ok = Rune::Core::goto_replace_hit($E, 1);
    is($ok, 1, "third forward replace-hit navigation succeeds");
    is_deeply([$E->{cy}, $E->{cx}],
        [1, 0], "third forward navigation lands on final replaced site");

    $ok = Rune::Core::goto_replace_hit($E, 1);
    is($ok, 2, "forward replace-hit navigation wraps");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0], "wrapped forward navigation returns to first replaced site");

    $ok = Rune::Core::goto_replace_hit($E, -1);
    is($ok, 2, "backward replace-hit navigation wraps");
    is_deeply([$E->{cy}, $E->{cx}],
        [1, 0], "wrapped backward navigation returns to last replaced site");
}

# --- ']r' and '[r' navigate replace hits via handle_normal ---
{
    my $E = Rune::Core::mk_state(
        lines => ['bar bar'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{last_replace_hits} = [{cy => 0, cx => 1}, {cy => 0, cx => 5}];

    RUNE::handle_normal($E, ']');
    is($E->{pending}, ']', "']' enters replace-hit navigation pending state");

    RUNE::handle_normal($E, 'r');
    is($E->{pending}, undef, "pending cleared after ']r'");
    is_deeply([$E->{cy}, $E->{cx}], [0, 1], "]r jumps to first replace hit");
    is(scalar @{$E->{jumpstack}},
        1, "]r pushes previous location onto jump stack");
    is_deeply([$E->{jumpstack}[-1]{cy}, $E->{jumpstack}[-1]{cx}],
        [0, 0], "]r stores the pre-navigation location as a jump");

    RUNE::handle_normal($E, '[');
    RUNE::handle_normal($E, 'r');
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 5], "[r jumps to the previous replace hit");
}

# --- replace-hit review list survives undo/redo but falls back to line-only ---
{
    my $E = Rune::Core::mk_state(
        lines => ['aa'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 2};

    ok(
        Rune::Core::replace_in_region($E, 'a', 'b'),
        "setup replace populates replace-hit review list"
    );
    ok(@{$E->{last_replace_hits}}, "replace-hit review list populated");

    Rune::Core::undo_save($E);
    is_deeply($E->{last_replace_hits},
        [], "fresh edit clears replace-hit review list");
    ok(!defined $E->{last_replace_nav},
        "fresh edit clears replace-hit navigator index");

    Rune::Core::insert_char($E, '!');
    $E->{last_replace_hits}  = [{cy => 0, cx => 1}, {cy => 0, cx => 2}];
    $E->{last_replace_nav}   = 1;
    $E->{last_replace_exact} = 1;

    ok(Rune::Core::undo_restore($E), "undo works after fresh edit");
    is_deeply(
        $E->{last_replace_hits},
        [{cy => 0, cx => 1}, {cy => 0, cx => 2}],
        "undo preserves replace-hit review list"
    );
    ok(!defined $E->{last_replace_nav},
        "undo resets replace-hit navigator index");
    ok(!$E->{last_replace_exact},
        "undo downgrades replace-hit navigation to line-only");
    is(Rune::Core::goto_replace_hit($E, 1),
        1, "replace-hit navigation still works after undo");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0], "after undo replace-hit navigation falls back to line start");

    ok(Rune::Core::redo_restore($E), "redo works after undo");
    is_deeply(
        $E->{last_replace_hits},
        [{cy => 0, cx => 1}, {cy => 0, cx => 2}],
        "redo preserves replace-hit review list"
    );
    ok(!defined $E->{last_replace_nav},
        "redo resets replace-hit navigator index");
    ok(!$E->{last_replace_exact},
        "redo keeps replace-hit navigation in line-only mode");
    is(Rune::Core::goto_replace_hit($E, -1),
        1, "replace-hit navigation still works after redo");
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0],
        "after redo replace-hit navigation still falls back to line start");
}

# --- 'M-d' deletes word forward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world today'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'world today',
        "M-d at start deletes first word and space");
    is($E->{cx}, 0, "cursor stays at position 0");
    ok($E->{dirty}, "dirty flag set");

    ok(Rune::Core::undo_restore($E), "undo works");
    is($E->{lines}[0], 'hello world today', "undo restores original");
}

# --- 'M-d' from middle of word deletes to end of word ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world'],
        cy    => 0,
        cx    => 2,                 # on the first 'l' of 'hello'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'heworld',
        "M-d from middle deletes rest of word and space");
    is($E->{cx}, 2, "cursor stays at same position");
}

# --- 'M-d' at end of line joins with next line's first word ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello', 'world today'],
        cy    => 0,
        cx    => 5,                          # at end of 'hello'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is_deeply($E->{lines}, ['hellotoday'],
        "M-d at EOL deletes into next line");
    is($E->{cx}, 5, "cursor stays at end of first word");
}

# --- 'M-d' on last word of buffer ---
{
    my $E = Rune::Core::mk_state(
        lines => ['only'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], '', "M-d on only word leaves empty line");
    is($E->{cx},       0,  "cursor at 0");
}

# --- 'M-d' skips whitespace then deletes word ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello   world'],
        cy    => 0,
        cx    => 5,                   # after 'hello', before spaces
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'hello',
        "M-d from whitespace deletes spaces and word");
    is($E->{cx}, 5, "cursor stays put");
}

# --- 'M-d' via handle_normal ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo bar baz'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, '<M-d>');

    is($E->{lines}[0], 'bar baz', "M-d via handle_normal works");
}

# --- 'C-w' deletes word backward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world today'],
        cy    => 0,
        cx    => 12,                      # at 't' of 'today'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is($E->{lines}[0], 'hello today', "C-w deletes word before cursor");
    is($E->{cx},       6,             "cursor moves back to where word was");
    ok($E->{dirty}, "dirty flag set");

    ok(Rune::Core::undo_restore($E), "undo works");
    is($E->{lines}[0], 'hello world today', "undo restores original");
}

# --- 'C-w' from middle of word deletes to start of word ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world'],
        cy    => 0,
        cx    => 8,                 # on 'r' of 'world'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is($E->{lines}[0], 'hello rld',
        "C-w from middle deletes to start of word");
    is($E->{cx}, 6, "cursor at where word started");
}

# --- 'C-w' at start of line joins with previous line ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world', 'today'],
        cy    => 1,
        cx    => 0,                          # at start of 'today'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is_deeply($E->{lines}, ['hello today'],
        "C-w at BOL deletes into previous line");
    is($E->{cy}, 0, "cursor moves to previous line");
    is($E->{cx}, 6, "cursor at join point");
}

# --- 'C-w' on first word of buffer ---
{
    my $E = Rune::Core::mk_state(
        lines => ['only'],
        cy    => 0,
        cx    => 4,          # at end of 'only'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is($E->{lines}[0], '', "C-w on only word leaves empty line");
    is($E->{cx},       0,  "cursor at 0");
}

# --- 'C-w' skips whitespace then deletes word ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello   world'],
        cy    => 0,
        cx    => 8,                   # on 'w' of 'world', after spaces
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is($E->{lines}[0], 'world', "C-w skips spaces and deletes previous word");
    is($E->{cx},       0,       "cursor at start");
}

# --- 'C-w' via handle_normal ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo bar baz'],
        cy    => 0,
        cx    => 11,                # at end
        mode  => 'NORMAL',
    );

    RUNE::handle_normal($E, '<C-w>');

    is($E->{lines}[0], 'foo bar ', "C-w via handle_normal works");
}

# --- 'C-w' at position 0 of first line is no-op ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    my $ok = Rune::Core::delete_word_back($E);

    ok(!$ok, "C-w at start of buffer returns false");
    is($E->{lines}[0], 'hello', "buffer unchanged");
}

# --- 'M-d' at end of last line is no-op ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello'],
        cy    => 0,
        cx    => 5,
        mode  => 'NORMAL',
    );

    my $ok = Rune::Core::delete_word_fwd($E);

    ok(!$ok, "M-d at end of buffer returns false");
    is($E->{lines}[0], 'hello', "buffer unchanged");
}

# --- 'M-d' on punctuation deletes punctuation run ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello;;; world'],
        cy    => 0,
        cx    => 5,                    # on first ';'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'helloworld',
        "M-d on punctuation deletes punctuation and trailing space");
    is($E->{cx}, 5, "cursor stays at position");
}

# --- 'M-d' on single punctuation char ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo; bar'],
        cy    => 0,
        cx    => 3,              # on ';'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'foobar',
        "M-d on single punctuation deletes it and trailing space");
}

# --- 'M-d' from whitespace before punctuation ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello  ;; world'],
        cy    => 0,
        cx    => 5,                     # on first space after 'hello'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'hello world',
        "M-d from whitespace deletes spaces and punctuation");
}

# --- 'M-d' mixed punctuation and words ---
{
    my $E = Rune::Core::mk_state(
        lines => ['a->b->c'],
        cy    => 0,
        cx    => 1,             # on '-'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_fwd($E);

    is($E->{lines}[0], 'ab->c', "M-d on -> deletes punctuation run only");
}

# --- 'C-w' on punctuation deletes punctuation run backward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello;;; world'],
        cy    => 0,
        cx    => 8,                    # on space after ';;;'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is($E->{lines}[0], 'hello world',
        "C-w before punctuation deletes punctuation run");
    is($E->{cx}, 5, "cursor moves back");
}

# --- 'C-w' from middle of punctuation run ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo!!! bar'],
        cy    => 0,
        cx    => 5,                # on third '!'
        mode  => 'NORMAL',
    );

    Rune::Core::undo_save($E);
    Rune::Core::delete_word_back($E);

    is($E->{lines}[0], 'foo! bar',
        "C-w from middle of punctuation deletes back to word");
}

# --- PageDown should NOT push to jumpstack ---
{
    my $E = Rune::Core::mk_state(
        lines  => [('line') x 100],    # 100 lines
        cy     => 0,
        cx     => 0,
        top    => 0,
        left   => 0,
        want_x => 0,
        mode   => 'NORMAL',
        rows   => 24,
        cols   => 80,
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    # Set a mark at line 0
    RUNE::handle_normal($E, 'm');
    is(scalar @{$E->{jumpstack}}, 1, "m pushes to jumpstack");
    is($E->{jumpstack}[0]{cy},    0, "mark is at line 0");

    # PageDown multiple times
    RUNE::handle_normal($E, '<PGDN>');
    RUNE::handle_normal($E, '<PGDN>');
    RUNE::handle_normal($E, '<PGDN>');

    is(scalar @{$E->{jumpstack}}, 1, "PageDown does NOT push to jumpstack");
    is($E->{jumpstack}[0]{cy},    0, "original mark still at line 0");
    is($E->{last_jump}{cy}, 0, "last_jump still points to original mark");
}

# --- PageUp should NOT push to jumpstack ---
{
    my $E = Rune::Core::mk_state(
        lines  => [('line') x 100],
        cy     => 99,
        cx     => 0,
        top    => 76,
        left   => 0,
        want_x => 0,
        mode   => 'NORMAL',
        rows   => 24,
        cols   => 80,
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    # Set a mark at line 99
    RUNE::handle_normal($E, 'm');
    is(scalar @{$E->{jumpstack}}, 1,  "m pushes to jumpstack");
    is($E->{jumpstack}[0]{cy},    99, "mark is at line 99");

    # PageUp multiple times
    RUNE::handle_normal($E, '<PGUP>');
    RUNE::handle_normal($E, '<PGUP>');
    RUNE::handle_normal($E, '<PGUP>');

    is(scalar @{$E->{jumpstack}}, 1,  "PageUp does NOT push to jumpstack");
    is($E->{jumpstack}[0]{cy},    99, "original mark still at line 99");
    is($E->{last_jump}{cy}, 99, "last_jump still points to original mark");
}

# --- Space (page down alias) should NOT push to jumpstack ---
{
    my $E = Rune::Core::mk_state(
        lines  => [('line') x 100],
        cy     => 0,
        cx     => 0,
        top    => 0,
        left   => 0,
        want_x => 0,
        mode   => 'NORMAL',
        rows   => 24,
        cols   => 80,
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    RUNE::handle_normal($E, 'm');
    RUNE::handle_normal($E, ' ');
    RUNE::handle_normal($E, ' ');

    is(scalar @{$E->{jumpstack}}, 1, "Space does NOT push to jumpstack");
}

# --- C-F (page down alias) should NOT push to jumpstack ---
{
    my $E = Rune::Core::mk_state(
        lines  => [('line') x 100],
        cy     => 0,
        cx     => 0,
        top    => 0,
        left   => 0,
        want_x => 0,
        mode   => 'NORMAL',
        rows   => 24,
        cols   => 80,
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    RUNE::handle_normal($E, 'm');
    RUNE::handle_normal($E, '<C-F>');
    RUNE::handle_normal($E, '<C-F>');

    is(scalar @{$E->{jumpstack}}, 1, "C-F does NOT push to jumpstack");
}

# --- C-B (page up alias) should NOT push to jumpstack ---
{
    my $E = Rune::Core::mk_state(
        lines  => [('line') x 100],
        cy     => 99,
        cx     => 0,
        top    => 76,
        left   => 0,
        want_x => 0,
        mode   => 'NORMAL',
        rows   => 24,
        cols   => 80,
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    RUNE::handle_normal($E, 'm');
    RUNE::handle_normal($E, '<C-B>');
    RUNE::handle_normal($E, '<C-B>');

    is(scalar @{$E->{jumpstack}}, 1, "C-B does NOT push to jumpstack");
}

# --- mark then PageDown then C-x C-x selects from mark, not from PageDown ---
{
    my $E = Rune::Core::mk_state(
        lines  => [('line') x 100],
        cy     => 0,
        cx     => 0,
        top    => 0,
        left   => 0,
        want_x => 0,
        mode   => 'NORMAL',
        rows   => 24,
        cols   => 80,
    );

    $E->{jumpstack} = [];
    $E->{last_jump} = undef;

    # Mark at line 0
    RUNE::handle_normal($E, 'm');

    # PageDown a few times to get to ~line 69
    RUNE::handle_normal($E, '<PGDN>');
    RUNE::handle_normal($E, '<PGDN>');
    RUNE::handle_normal($E, '<PGDN>');

    ok($E->{cy} > 50, "cursor moved well past line 50");

    # Now C-x C-x to set region
    RUNE::handle_normal($E, '<C-X>');
    RUNE::handle_normal($E, '<C-X>');

    ok($E->{region_active}, "region is active");
    is($E->{region_anchor}{cy},
        0, "region anchor is at original mark (line 0)");
    is($E->{region_point}{cy}, $E->{cy}, "region point is at current cursor");
}

# --- '%' on opening brace jumps to matching closing brace ---
{
    my $E = Rune::Core::mk_state(
        lines => ['if (x) { foo(); }'],
        cy    => 0,
        cx    => 7,                       # on '{'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    my $ok = Rune::Core::match_bracket($E);

    ok($ok, "match_bracket returns true");
    is($E->{cx}, 16, "cursor jumps to matching '}'");
}

# --- '%' on closing brace jumps to matching opening brace ---
{
    my $E = Rune::Core::mk_state(
        lines => ['if (x) { foo(); }'],
        cy    => 0,
        cx    => 16,                      # on '}'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    my $ok = Rune::Core::match_bracket($E);

    ok($ok, "match_bracket returns true");
    is($E->{cx}, 7, "cursor jumps to matching '{'");
}

# --- '%' on opening paren jumps to matching closing paren ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo(bar(baz))'],
        cy    => 0,
        cx    => 3,                   # on first '('
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cx}, 12, "cursor jumps to outermost ')'");
}

# --- '%' on inner paren matches inner paren ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo(bar(baz))'],
        cy    => 0,
        cx    => 7,                   # on inner '('
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cx}, 11, "cursor jumps to inner ')'");
}

# --- '%' on square brackets ---
{
    my $E = Rune::Core::mk_state(
        lines => ['arr[i][j]'],
        cy    => 0,
        cx    => 3,               # on first '['
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cx}, 5, "cursor jumps to matching ']'");
}

# --- '%' on angle brackets ---
{
    my $E = Rune::Core::mk_state(
        lines => ['vector<map<int,int>>'],
        cy    => 0,
        cx    => 6,                          # on first '<'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cx}, 19, "cursor jumps to outermost '>'");
}

# --- '%' across multiple lines ---
{
    my $E = Rune::Core::mk_state(
        lines => ['function foo() {', '    bar();', '    baz();', '}'],
        cy    => 0,
        cx    => 15,         # on '{'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cy}, 3, "cursor jumps to line with matching '}'");
    is($E->{cx}, 0, "cursor on the '}'");
}

# --- '%' backward across multiple lines ---
{
    my $E = Rune::Core::mk_state(
        lines => ['function foo() {', '    bar();', '    baz();', '}'],
        cy    => 3,
        cx    => 0,          # on '}'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cy}, 0,  "cursor jumps back to line with '{'");
    is($E->{cx}, 15, "cursor on the '{'");
}

# --- '%' with nested mixed brackets ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo({ bar: [1, 2] })'],
        cy    => 0,
        cx    => 3,                          # on '('
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cx}, 19, "cursor jumps to matching ')' ignoring nested {[]}");
}

# --- '%' on non-bracket character returns false ---
{
    my $E = Rune::Core::mk_state(
        lines => ['hello world'],
        cy    => 0,
        cx    => 0,                 # on 'h'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    my $ok = Rune::Core::match_bracket($E);

    ok(!$ok, "match_bracket returns false when not on bracket");
    is($E->{cx}, 0, "cursor unchanged");
}

# --- '%' with no matching bracket returns false ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo(bar'],
        cy    => 0,
        cx    => 3,             # on '(' with no matching ')'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    my $ok = Rune::Core::match_bracket($E);

    ok(!$ok, "match_bracket returns false when no match found");
    is($E->{cx}, 3, "cursor unchanged");
}

# --- '%' via handle_normal (no region active) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['(foo)'],
        cy    => 0,
        cx    => 0,           # on '('
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;
    $E->{jumpstack}     = [];

    RUNE::handle_normal($E, '%');

    is($E->{cx}, 4, "'%' via handle_normal jumps to matching bracket");
}

# --- '%' toggles back and forth ---
{
    my $E = Rune::Core::mk_state(
        lines => ['{foo}'],
        cy    => 0,
        cx    => 0,           # on '{'
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);
    is($E->{cx}, 4, "first '%' jumps to '}'");

    Rune::Core::match_bracket($E);
    is($E->{cx}, 0, "second '%' jumps back to '{'");
}

# --- '%' at end of line ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo(', 'bar)'],
        cy    => 0,
        cx    => 3,                  # on '(' at end of line
        mode  => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    is($E->{cy}, 1, "cursor jumps to next line");
    is($E->{cx}, 3, "cursor on matching ')'");
}

# --- '%' does not interfere with region '%' (search/replace) ---
{
    my $E = Rune::Core::mk_state(
        lines => ['(foo)'],
        cy    => 0,
        cx    => 0,
        mode  => 'NORMAL',
    );

    # With region active, '%' should do search/replace, not bracket match
    $E->{region_active} = 1;
    $E->{region_anchor} = {cy => 0, cx => 0};
    $E->{region_point}  = {cy => 0, cx => 5};

    # Mock prompt
    my @prompt_responses = ('foo', 'bar');
    no warnings 'redefine';
    local *RUNE::prompt = sub { shift @prompt_responses };

    RUNE::handle_normal($E, '%');

    is($E->{lines}[0], '(bar)', "'%' with region active does search/replace");
}

# --- '%' known limitation: matches brackets inside string literals ---
# This documents current naive behavior. Bracket matching does not
# account for brackets inside strings, so this test may need updating
# if we add string-awareness in the future.
{
    my $E = Rune::Core::mk_state(
        lines => [
            'sub foo {',
            '    my %hash = ( \'}\' => \'{\' );',
            '    return 1;', '}',
        ],
        cy   => 0,
        cx   => 8,          # on opening '{' of sub
        mode => 'NORMAL',
    );

    $E->{region_active} = 0;

    Rune::Core::match_bracket($E);

    # Naive matching finds the '}' inside the string on line 1,
    # NOT the actual closing brace on line 3.
    # This is a known limitation.
    is($E->{cy}, 1,  "KNOWN LIMITATION: naive match finds '}' inside string");
    is($E->{cx}, 18, "cursor on '}' inside string literal");

    # If we later add string-awareness, the correct behavior would be:
    # is($E->{cy}, 3, "cursor jumps to actual closing brace");
    # is($E->{cx}, 0, "cursor on closing '}'");
}

# --- startup supports +line:col file syntax ---
{
    my ($fh, $path) = tempfile();
    print {$fh} "one\ntwo\nthree\n" or die "write tempfile: $!";
    close $fh                       or die "close tempfile: $!";

    my $seen;
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_enter_raw = sub { };
    local *RUNE::term_leave_raw = sub { };
    local *RUNE::event_loop     = sub { $seen = $_[0] };

    is(RUNE::main('+2:3', $path), 0, "main exits 0 with startup location");
    is($seen->{filename},         $path, "startup state keeps filename");
    is($seen->{cy},               1,     "startup +2:3 moves to line 2");
    is($seen->{cx},               2,     "startup +2:3 moves to column 3");
}

# --- startup supports +line file syntax ---
{
    my ($fh, $path) = tempfile();
    print {$fh} "one\ntwo\nthree\n" or die "write tempfile: $!";
    close $fh                       or die "close tempfile: $!";

    my $seen;
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_enter_raw = sub { };
    local *RUNE::term_leave_raw = sub { };
    local *RUNE::event_loop     = sub { $seen = $_[0] };

    is(RUNE::main('+3', $path),
        0, "main exits 0 with line-only startup location");
    is($seen->{filename}, $path, "line-only startup state keeps filename");
    is($seen->{cy},       2,     "startup +3 moves to line 3");
    is($seen->{cx},       0,     "startup +3 defaults to column 1");
}

# --- trailing file +line syntax is rejected ---
{
    my ($fh, $path) = tempfile();
    print {$fh} "one\ntwo\nthree\n" or die "write tempfile: $!";
    close $fh                       or die "close tempfile: $!";

    my @warn;
    my $entered_raw = 0;
    local $SIG{__WARN__} = sub { push @warn, @_ };
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_enter_raw = sub { $entered_raw = 1 };
    local *RUNE::term_leave_raw = sub { };
    local *RUNE::event_loop     = sub { die "event_loop should not run" };

    is(RUNE::main($path, '+2:3'),
        2, "legacy trailing startup syntax exits with usage error");
    ok(!$entered_raw, "invalid startup syntax does not enter raw mode");
    like(
        join('', @warn),
        qr/startup location must come before the filename/,
        "error explains forward-binding startup syntax"
    );
}

# --- dangling startup location is rejected ---
{
    my @warn;
    my $entered_raw = 0;
    local $SIG{__WARN__} = sub { push @warn, @_ };
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_enter_raw = sub { $entered_raw = 1 };
    local *RUNE::term_leave_raw = sub { };
    local *RUNE::event_loop     = sub { die "event_loop should not run" };

    is(RUNE::main('+2:3'), 2,
        "missing filename after startup location exits with usage error");
    ok(!$entered_raw, "dangling startup location does not enter raw mode");
    like(
        join('', @warn),
        qr/missing file after startup location/,
        "error reports missing filename"
    );
}

# --- argv parser builds a multi-file queue ---
{
    my ($fh1, $path1) = tempfile();
    my ($fh2, $path2) = tempfile();
    my ($fh3, $path3) = tempfile();
    close $fh1 or die "close tempfile: $!";
    close $fh2 or die "close tempfile: $!";
    close $fh3 or die "close tempfile: $!";

    my ($queue, $err)
      = RUNE::_parse_argv_queue($path1, '+2', $path2, '+3:4', $path3);

    is($err, undef, "queue parse succeeds");
    is_deeply(
        $queue,
        [
            {filename => $path1, startup_loc => undef},
            {filename => $path2, startup_loc => '+2'},
            {filename => $path3, startup_loc => '+3:4'},
        ],
        "startup locations bind to the immediately following file"
    );
}

# --- argv parser accepts --repl command string ---
{
    my ($fh, $path) = tempfile();
    close $fh or die "close tempfile: $!";

    my ($queue, $err, $opt)
      = RUNE::_parse_argv_queue('--repl', 'perl -de0', '+2', $path);

    is($err, undef, "repl command parse succeeds");
    is_deeply(
        $queue,
        [{filename => $path, startup_loc => '+2'}],
        "--repl does not disturb startup location binding"
    );
    is($opt->{repl_cmd}, 'perl -de0', "--repl stores the command string");
}

# --- argv parser accepts --repl=command string ---
{
    my ($queue, $err, $opt) = RUNE::_parse_argv_queue('--repl=./osi --flag');

    is($err, undef, "--repl= parse succeeds");
    is_deeply(
        $queue,
        [{filename => '', startup_loc => undef}],
        "--repl alone opens an empty buffer"
    );
    is($opt->{repl_cmd}, './osi --flag', "--repl= stores the command string");
}

# --- argv parser rejects missing --repl command ---
{
    my ($queue, $err) = RUNE::_parse_argv_queue('--repl');

    is($queue, undef, "no queue returned on missing repl command");
    like(
        $err,
        qr/missing command after --repl/,
        "missing repl command is rejected"
    );
}

# --- argv parser rejects consecutive startup locations ---
{
    my ($fh, $path) = tempfile();
    close $fh or die "close tempfile: $!";

    my ($queue, $err) = RUNE::_parse_argv_queue('+2', '+3', $path);

    is($queue, undef, "no queue returned on invalid argv");
    like(
        $err,
        qr/missing file after startup location/,
        "consecutive startup locations are rejected"
    );
}

# --- clean q advances through the queued files ---
{
    my ($fh1, $path1) = tempfile();
    my ($fh2, $path2) = tempfile();
    my ($fh3, $path3) = tempfile();
    print {$fh1} "one\n"         or die "write tempfile: $!";
    print {$fh2} "alpha\nbeta\n" or die "write tempfile: $!";
    print {$fh3} "x\ny\nz\n"     or die "write tempfile: $!";
    close $fh1 or die "close tempfile: $!";
    close $fh2 or die "close tempfile: $!";
    close $fh3 or die "close tempfile: $!";

    my @seen;
    my $entered = 0;
    my $left    = 0;
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_enter_raw = sub { $entered++ };
    local *RUNE::term_leave_raw = sub { $left++ };
    local *RUNE::event_loop     = sub {
        my ($E) = @_;
        push @seen,
          {filename => $E->{filename}, cy => $E->{cy}, cx => $E->{cx},};
        RUNE::try_quit($E, 0);
    };

    is(RUNE::main($path1, '+2', $path2, '+3:2', $path3),
        0, "main exits 0 after walking the queue");
    is($entered, 1, "raw mode entered once for the whole queue");
    is($left,    1, "raw mode left once for the whole queue");
    is_deeply(
        \@seen,
        [
            {filename => $path1, cy => 0, cx => 0},
            {filename => $path2, cy => 1, cx => 0},
            {filename => $path3, cy => 2, cx => 1},
        ],
        "queued files open in order with their own startup locations"
    );
}

# --- force quit aborts the remaining queued files ---
{
    my ($fh1, $path1) = tempfile();
    my ($fh2, $path2) = tempfile();
    close $fh1 or die "close tempfile: $!";
    close $fh2 or die "close tempfile: $!";

    my @seen;
    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::term_enter_raw = sub { };
    local *RUNE::term_leave_raw = sub { };
    local *RUNE::event_loop     = sub {
        my ($E) = @_;
        push @seen, $E->{filename};
        RUNE::try_quit($E, 1);
    };

    is(RUNE::main($path1, $path2), 0, "main exits 0 after force quit");
    is_deeply(\@seen, [$path1], "force quit aborts the remaining queue");
}

# --- save preserves existing chmod bits ---
{
    my ($fh, $path) = tempfile();
    print {$fh} "echo old\n" or die "write tempfile: $!";
    close $fh                or die "close tempfile: $!";
    chmod 0755, $path or die "chmod tempfile: $!";

    my $E = Rune::Core::mk_state(
        lines    => ['echo new'],
        filename => $path,
        dirty    => 1,
    );

    ok(RUNE::save_file($E), "save_file succeeds");

    open my $rfh, '<', $path or die "open saved file: $!";
    my $saved = do { local $/; <$rfh> };
    close $rfh or die "close saved file: $!";

    is($saved, "echo new\n",           "save_file writes updated contents");
    is((stat($path))[2] & 07777, 0755, "save_file preserves mode bits");
    is($E->{dirty},              0,    "save_file clears dirty flag");
}

# --- raw mode toggles bracketed paste ---
{
    my @modes;
    my $out = '';

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadMode = sub { push @modes, $_[0] };

    local *STDOUT;
    open STDOUT, '>', \$out or die "open STDOUT: $!";

    RUNE::term_enter_raw();
    RUNE::term_leave_raw();

    is_deeply(\@modes, ['raw', 'restore'], "raw mode entered and restored");
    like($out, qr/\e\[\?2004h/, "term_enter_raw enables bracketed paste");
    like($out, qr/\e\[\?2004l/, "term_leave_raw disables bracketed paste");
}

# --- bracketed paste input is decoded as one event ---
{
    my @in     = ("\e", '[', '2', '0', '0', '~');
    my @chunks = ("a\r\nb\rc\e[201~");

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey           = sub { shift @in };
    local *RUNE::_read_paste_chunk = sub { shift @chunks };

    my $ev = RUNE::read_input_event();

    is($ev->{type}, 'paste',   "read_input_event returns a paste event");
    is($ev->{text}, "a\nb\nc", "paste event normalizes line endings");
    is_deeply(\@in, [], "read_input_event consumes the opener via ReadKey");
    is_deeply(\@chunks, [], "bracketed paste consumes chunked paste data");
}

# --- bracketed paste body may already be buffered by ReadKey ---
{
    my @in = split //, "\e[200~buffered\e[201~";

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey = sub { shift @in };

    my $ev = RUNE::read_input_event();

    is($ev->{type}, 'paste',
        "read_input_event returns buffered ReadKey paste as a paste event");
    is($ev->{text}, 'buffered',
        "bracketed paste body is read from ReadKey without sysread");
    is_deeply(\@in, [], "buffered paste consumes terminator");
}

# --- Ctrl-R is decoded as redo ---
{
    my @in = ("\x12");

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey = sub { shift @in };

    my $ev = RUNE::read_input_event();

    is_deeply(
        $ev,
        {type => 'key', key => '<C-R>'},
        "read_input_event decodes Ctrl-R"
    );
}

# --- Ctrl-E is decoded as REPL send ---
{
    my @in = ("\x05");

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey = sub { shift @in };

    my $ev = RUNE::read_input_event();

    is_deeply(
        $ev,
        {type => 'key', key => '<C-E>'},
        "read_input_event decodes Ctrl-E"
    );
}

# --- bracketed paste end marker can arrive in fragments ---
{
    my @in     = ("\e",    '[', '2', '0', '0', '~');
    my @chunks = ("a\e[2", "01~");

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey           = sub { shift @in };
    local *RUNE::_read_paste_chunk = sub { shift @chunks };

    my $ev = RUNE::read_input_event();

    is($ev->{type}, 'paste',
        "fragmented terminator still yields a paste event");
    is($ev->{text}, 'a',
        "fragmented bracketed-paste terminator is not inserted into the buffer"
    );
}

# --- bracketed paste switches to chunk reads after the opener ---
{
    my @in        = ("\e", '[', '2', '0', '0', '~');
    my @chunks    = ("payload\e[201~");
    my $saw_chunk = 0;

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey = sub {
        die "payload should not be read byte-by-byte" if !@in;
        return shift @in;
    };
    local *RUNE::_read_paste_chunk = sub {
        $saw_chunk++;
        return shift @chunks;
    };

    my $ev = RUNE::read_input_event();

    is($ev->{text}, 'payload', "chunked paste text is returned intact");
    is($saw_chunk, 1,
        "read_input_event switched to chunk reading in paste mode");
}

# --- bracketed paste shows growing progress while reading chunks ---
{
    my $E      = Rune::Core::mk_state(lines => [''], mode => 'INSERT');
    my @in     = ("\e", '[', '2', '0', '0', '~');
    my @chunks = (('a' x 1500), ('b' x 700) . "\e[201~");
    my @seen;

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::ReadKey           = sub { shift @in };
    local *RUNE::_read_paste_chunk = sub { shift @chunks };
    local *RUNE::render            = sub {
        my ($st) = @_;
        push @seen, $st->{status_msg};
    };

    my $ev = RUNE::read_input_event($E);

    is(length($ev->{text}), 2200, "full pasted payload returned");
    like(
        $seen[0],
        qr/^pasting .* 2 KB$/,
        "first progress update shows initial size"
    );
    like(
        $seen[1],
        qr/^pasting .* 3 KB$/,
        "second progress update shows growing size"
    );
}

# --- bracketed paste in INSERT inserts once and undoes once ---
{
    my $E = Rune::Core::mk_state(
        lines => ['tail'],
        cx    => 0,
        cy    => 0,
        mode  => 'INSERT',
    );

    RUNE::dispatch_input($E, {type => 'paste', text => "foo\nbar\n"});

    is(buf($E), "foo\nbar\ntail", "paste inserts whole block at cursor");
    is_deeply([$E->{cy}, $E->{cx}], [2, 0],
        "cursor lands after pasted block");
    ok($E->{dirty},                  "paste marks buffer dirty");
    ok(Rune::Core::undo_restore($E), "bulk paste is a single undo step");
    is(buf($E), "tail", "undo restores pre-paste buffer");
}

# --- bracketed paste is ignored in NORMAL mode ---
{
    my $E = Rune::Core::mk_state(
        lines => ['abc'],
        cx    => 1,
        cy    => 0,
        mode  => 'NORMAL',
    );

    RUNE::dispatch_input($E, {type => 'paste', text => 'ZZ'});

    is(buf($E),     "abc", "normal-mode paste does not modify the buffer");
    is($E->{dirty}, 0,     "normal-mode paste keeps buffer clean");
    like(
        $E->{status_msg},
        qr/paste ignored/i,
        "normal-mode paste reports status"
    );
}

# --- prompts accept pasted text and strip trailing newlines ---
{
    my $E      = Rune::Core::mk_state(lines => ['']);
    my @events = (
        {type => 'paste', text => "tmp/file.txt\n"},
        {type => 'key',   key  => '<ENTER>'},
    );

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::read_input_event = sub { shift @events };
    local *RUNE::render           = sub { };

    my $answer = RUNE::prompt($E, "Write file: ");

    is($answer, 'tmp/file.txt',
        "prompt pastes text without trailing newline");
}

# --- '?' via handle_normal starts backward search ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'bar foo', 'baz'],
        cy    => 1,
        cx    => 4,
        mode  => 'NORMAL',
    );

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::prompt = sub {'foo'};

    RUNE::handle_normal($E, '?');

    is_deeply([$E->{cy}, $E->{cx}], [0, 0], "'?' finds previous match");
    is($E->{last_search},     'foo', "backward search stores pattern");
    is($E->{last_search_dir}, -1,    "backward search stores direction");
}

# --- 'n' follows backward search direction after '?' ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'bar foo', 'baz foo'],
        cy    => 2,
        cx    => 4,
        mode  => 'NORMAL',
    );

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::prompt = sub {'foo'};

    RUNE::handle_normal($E, '?');
    is_deeply([$E->{cy}, $E->{cx}],
        [1, 4], "first '?' finds nearest previous match");

    RUNE::handle_normal($E, 'n');
    is_deeply([$E->{cy}, $E->{cx}],
        [0, 0], "'n' continues backward after '?'");
}

# --- empty '/' after backward search reuses pattern forward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'bar foo', 'baz foo'],
        cy    => 1,
        cx    => 4,
        mode  => 'NORMAL',
    );
    Rune::Core::set_last_search($E, 'foo', -1);

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::prompt = sub {''};

    RUNE::handle_normal($E, '/');

    is_deeply([$E->{cy}, $E->{cx}],
        [2, 4], "empty '/' reuses last pattern in forward direction");
    is($E->{last_search},     'foo', "empty '/' keeps last pattern");
    is($E->{last_search_dir}, 1,     "empty '/' flips direction to forward");
}

# --- empty '?' after forward search reuses pattern backward ---
{
    my $E = Rune::Core::mk_state(
        lines => ['foo', 'bar foo', 'baz foo'],
        cy    => 2,
        cx    => 4,
        mode  => 'NORMAL',
    );
    Rune::Core::set_last_search($E, 'foo', 1);

    no warnings 'redefine';
    no warnings 'once';
    local *RUNE::prompt = sub {''};

    RUNE::handle_normal($E, '?');

    is_deeply([$E->{cy}, $E->{cx}],
        [1, 4], "empty '?' reuses last pattern in backward direction");
    is($E->{last_search},     'foo', "empty '?' keeps last pattern");
    is($E->{last_search_dir}, -1,    "empty '?' flips direction to backward");
}

# --- bracketed paste drives far fewer redraws than per-char input ---
{
    my $txt = join "", map {"line $_\n"} 1 .. 2000;

    my @char_events = map {
        $_ eq "\n"
          ? {type => 'key', key => '<ENTER>'}
          : {type => 'key', key => $_}
    } split //, $txt;

    push @char_events, {type => 'key', key => '<ESC>'},
      {type => 'key', key => 'Q'};

    my @paste_events = (
        {type => 'paste', text => $txt},
        {type => 'key',   key  => '<ESC>'},
        {type => 'key',   key  => 'Q'},
    );

    my $run_loop = sub {
        my (@events) = @_;
        my $E = Rune::Core::mk_state(
            lines => [''],
            cx    => 0,
            cy    => 0,
            mode  => 'INSERT',
            rows  => 24,
            cols  => 80,
        );
        my $renders = 0;

        no warnings 'redefine';
        no warnings 'once';
        local *RUNE::term_update_size   = sub { };
        local *RUNE::maybe_clear_status = sub { };
        local *RUNE::render             = sub { $renders++ };
        local *RUNE::read_input_event   = sub { shift @events };

        RUNE::event_loop($E);
        return ($E, $renders);
    };

    my ($paste_E, $paste_renders) = $run_loop->(@paste_events);
    my ($char_E,  $char_renders)  = $run_loop->(@char_events);

    is(buf($paste_E), buf($char_E),
        "bulk paste and per-char input reach same buffer");
    is($paste_renders, 3, "bulk paste redraws once per high-level event");
    is(
        $char_renders,
        length($txt) + 2,
        "per-char input redraws once per character plus exit keys"
    );
    cmp_ok(
        $char_renders, '>',
        $paste_renders * 100,
        "per-char input causes dramatically more redraws"
    );
}

done_testing;
