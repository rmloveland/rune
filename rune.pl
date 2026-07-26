#!/usr/bin/env perl

use strict;
use warnings;

# ============================
# Core (unit-testable) section
# ============================
package Rune::Core;
use strict;
use warnings;

sub mk_state {
    my (%opt) = @_;
    my $lines = $opt{lines} // [''];
    $lines = [''] if !@$lines;

    my $E = {
        lines    => [@$lines],
        cx       => $opt{cx}   // 0,
        cy       => $opt{cy}   // 0,
        top      => $opt{top}  // 0,
        left     => $opt{left} // 0,    # horizontal scroll (char offset)
        want_x   => $opt{want_x},             # filled below if undef
        mode     => $opt{mode} // 'NORMAL',
        pending  => undef,
        filename => $opt{filename} // '',
        dirty    => $opt{dirty}    // 0,
        status_msg        => '',
        status_until      => 0,
        yank_line         => '',
        has_yank          => 0,
        last_search       => '',
        has_search        => 0,
        jumpstack         => [],
        last_replace_hits => [],
        last_replace_nav  => undef,
        undo_stack        => [],
        redo_stack        => [],
        undo_max          => 200,
        rows              => $opt{rows} // 24,
        cols              => $opt{cols} // 80,
        repl_cmd          => $opt{repl_cmd},
        queue_index       => $opt{queue_index},
        queue_total       => $opt{queue_total},
        undo              => undef,
        insert_burst      => 0,
        quit              => 0,
        quit_all          => 0,
    };
}

sub _pos_le {
    my ($ay, $ax, $by, $bx) = @_;
    return 1 if $ay < $by;
    return 0 if $ay > $by;
    return $ax <= $bx;
}

sub region_bounds {
    my ($E) = @_;
    return undef if !$E->{region_active};
    my ($ay, $ax) = ($E->{region_anchor}{cy}, $E->{region_anchor}{cx});
    my ($by, $bx) = ($E->{region_point}{cy},  $E->{region_point}{cx});

    # normalize so (sy,sx) <= (ey,ex)
    if (!_pos_le($ay, $ax, $by, $bx)) {
        ($ay, $ax, $by, $bx) = ($by, $bx, $ay, $ax);
    }
    return ($ay, $ax, $by, $bx);
}

sub clear_region {
    my ($E) = @_;
    $E->{region_active} = 0;
    $E->{region_anchor} = undef;
    $E->{region_point}  = undef;
    return;
}

sub region_text {
    my ($E) = @_;
    my ($sy, $sx, $ey, $ex) = region_bounds($E);
    return undef if !defined $sy;

    my @lines = @{$E->{lines}};

    if ($sy == $ey) {
        my $line = $lines[$sy] // '';
        return substr($line, $sx, $ex - $sx);
    }

    my $out   = '';
    my $first = $lines[$sy] // '';
    $out .= substr($first, $sx) . "\n";
    for my $y ($sy + 1 .. $ey - 1) {
        $out .= ($lines[$y] // '') . "\n";
    }
    my $last = $lines[$ey] // '';
    $out .= substr($last, 0, $ex);

    return $out;
}

sub line_text {
    my ($E) = @_;
    return $E->{lines}[$E->{cy}] // '';
}

sub yank_region {
    my ($E) = @_;
    my $out = region_text($E);
    return 0 if !defined $out;

    $E->{yank_kind} = 'char';
    $E->{yank_text} = $out;
    $E->{has_yank}  = 1;
    _clipboard_copy($out);
    return 1;
}

sub _clipboard_copy {
    my ($text) = @_;
    return if !defined($text);

    my @cmd;
    if ($^O eq 'darwin') {
        @cmd = ('pbcopy');
    }
    elsif ($^O eq 'MSWin32') {
        @cmd = ('cmd', '/c', 'clip');
    }
    else {
        # Linux/Unix best-effort
        @cmd = ('wl-copy') if _have_prog('wl-copy');
        @cmd = ('xclip', '-selection', 'clipboard')
          if !@cmd && _have_prog('xclip');
        @cmd = ('xsel', '--clipboard', '--input')
          if !@cmd && _have_prog('xsel');
        return if !@cmd;    # no clipboard tool found
    }

    open my $fh, '|-', @cmd or return;
    print {$fh} $text;
    close $fh;
    return;
}

sub _have_prog {
    my ($p) = @_;
    for my $dir (split /:/, ($ENV{PATH} // '')) {
        my $path = "$dir/$p";
        return 1 if -x $path;
    }
    return 0;
}

sub delete_region {
    my ($E) = @_;
    my ($sy, $sx, $ey, $ex) = region_bounds($E);
    return 0 if !defined $sy;

    yank_region($E);

    if ($sy == $ey) {
        my $line = $E->{lines}[$sy] // '';
        substr($line, $sx, $ex - $sx, '');
        $E->{lines}[$sy] = $line;
    }
    else {
        my $first = $E->{lines}[$sy] // '';
        my $last  = $E->{lines}[$ey] // '';
        my $new   = substr($first, 0, $sx) . substr($last, $ex);

        splice @{$E->{lines}}, $sy, ($ey - $sy + 1), $new;
    }

    $E->{cy}     = $sy;
    $E->{cx}     = $sx;
    $E->{want_x} = $sx;

    $E->{dirty} = 1;
    clamp_cursor($E);
    ensure_cursor_visible($E);
    clear_region($E);
    return 1;
}

sub shell_on_region {
    my ($E, $cmd) = @_;
    return 0 if !$E->{region_active};
    return 0 if !defined($cmd) || $cmd eq '';

    my ($sy, $sx, $ey, $ex) = region_bounds($E);
    return 0 if !defined $sy;

    my $input = region_text($E);
    return 0 if !defined $input;

    # Run command, capture stdout and stderr
    my ($output, $ok) = _run_shell_cmd($cmd, $input);

    # Delete the region (inline from delete_region, but without the yank)
    if ($sy == $ey) {
        my $line = $E->{lines}[$sy] // '';
        substr($line, $sx, $ex - $sx, '');
        $E->{lines}[$sy] = $line;
    }
    else {
        my $first = $E->{lines}[$sy] // '';
        my $last  = $E->{lines}[$ey] // '';
        my $new   = substr($first, 0, $sx) . substr($last, $ex);
        splice @{$E->{lines}}, $sy, ($ey - $sy + 1), $new;
    }

    # Insert the output at the deletion point
    _insert_text_at($E, $sy, $sx, $output);

    $E->{cy}     = $sy;
    $E->{cx}     = $sx;
    $E->{want_x} = $sx;
    $E->{dirty}  = 1;

    clamp_cursor($E);
    ensure_cursor_visible($E);
    clear_region($E);

    return 1;
}

sub _run_shell_cmd {
    my ($cmd, $input) = @_;

    use IPC::Open3;
    use Symbol 'gensym';

    my ($wtr, $rdr, $err);
    $err = gensym;

    my $pid = eval { open3($wtr, $rdr, $err, $cmd) };
    if (!$pid) {
        return ("command failed: $@", 0);
    }

    print $wtr $input;
    close $wtr;

    my $stdout = do { local $/; <$rdr> };
    my $stderr = do { local $/; <$err> };

    close $rdr;
    close $err;

    waitpid($pid, 0);
    my $exit_code = $? >> 8;

    if ($exit_code != 0) {
        return ($stderr // '', 0);
    }

    return ($stdout // '', 1);
}

sub _insert_text_at {
    my ($E, $y, $x, $text) = @_;
    return if !defined($text) || $text eq '';

    my @parts = split /\n/, $text, -1;

    my $line  = $E->{lines}[$y] // '';
    my $left  = substr($line, 0, $x);
    my $right = substr($line, $x);

    if (@parts <= 1) {

        # Single line insert (no newlines in text)
        my $ins = @parts ? $parts[0] : '';
        $E->{lines}[$y] = $left . $ins . $right;
        return;
    }

    # Multi-line insert
    my $first = shift @parts;
    my $last  = pop @parts;

    my @new = ($left . $first, @parts, $last . $right);
    splice @{$E->{lines}}, $y, 1, @new;

    return;
}

sub replace_in_region {
    my ($E, $search, $replace) = @_;
    return 0 if !$E->{region_active};
    return 0 if !defined($search) || $search eq '';
    $replace //= '';

    my ($sy, $sx, $ey, $ex) = region_bounds($E);
    return 0 if !defined $sy;

    # Find all matches within region bounds
    my @matches;

    for my $y ($sy .. $ey) {
        my $line    = $E->{lines}[$y] // '';
        my $start_x = ($y == $sy) ? $sx : 0;
        my $end_x   = ($y == $ey) ? $ex : length($line);

        my $pos = $start_x;
        while (1) {
            my $found = index($line, $search, $pos);
            last if $found < 0;
            last if $found + length($search) > $end_x;
            push @matches, {y => $y, x => $found};
            $pos = $found + 1;
        }
    }

    return 0 if !@matches;

    # Replace in forward order, adjusting x positions as we go
    my $len_diff          = length($replace) - length($search);
    my $last_y            = -1;
    my $cumulative_offset = 0;
    my @hits;

    for my $m (@matches) {

        # Reset offset when we move to a new line
        if ($m->{y} != $last_y) {
            $cumulative_offset = 0;
            $last_y            = $m->{y};
        }

        undo_take($E);

        my $adjusted_x = $m->{x} + $cumulative_offset;
        my $line       = $E->{lines}[$m->{y}];
        substr($line, $adjusted_x, length($search), $replace);
        $E->{lines}[$m->{y}] = $line;
        push @hits, {cy => $m->{y}, cx => $adjusted_x};

        $cumulative_offset += $len_diff;
    }

    $E->{dirty}              = 1;
    $E->{last_replace_hits}  = [@hits];
    $E->{last_replace_nav}   = undef;
    $E->{last_replace_exact} = 1;
    clear_region($E);

    return scalar @matches;
}

sub goto_replace_hit {
    my ($E, $dir) = @_;
    my $hits = $E->{last_replace_hits} ||= [];
    return 0 if !@$hits;

    $dir = ($dir && $dir < 0) ? -1 : 1;

    my $i;
    my $rc = 1;

    if (   !defined($E->{last_replace_nav})
        || $E->{last_replace_nav} < 0
        || $E->{last_replace_nav} > $#$hits)
    {
        $i = $dir > 0 ? 0 : $#$hits;
    }
    else {
        $i = $E->{last_replace_nav} + $dir;
        if ($i > $#$hits) {
            $i  = 0;
            $rc = 2;
        }
        elsif ($i < 0) {
            $i  = $#$hits;
            $rc = 2;
        }
    }

    $E->{last_replace_nav} = $i;
    $E->{cy}               = $hits->[$i]{cy};
    $E->{cx}
      = (!defined($E->{last_replace_exact}) || $E->{last_replace_exact})
      ? $hits->[$i]{cx}
      : 0;
    $E->{want_x} = $E->{cx};
    clamp_cursor($E);
    ensure_cursor_visible($E);
    return $rc;
}

sub push_jump {
    my ($E) = @_;
    my $st  = $E->{jumpstack} ||= [];

    # Dedup: don't push identical consecutive locations
    if (@$st) {
        my $t = $st->[-1];
        return if $t->{cy} == $E->{cy} && $t->{cx} == $E->{cx};
    }

    $E->{last_jump} = {cy => $E->{cy}, cx => $E->{cx}};    # before you move

    push @$st,
      {
        cy     => $E->{cy},
        cx     => $E->{cx},
        top    => $E->{top},
        left   => $E->{left} // 0,
        want_x => $E->{want_x}
      };
    shift @$st while @$st > 100;    # cap to something small
    return;
}

sub jump_back {
    my ($E) = @_;
    my $st  = $E->{jumpstack} ||= [];
    return 0 if !@$st;

    my $t = pop @$st;
    $E->{cy}     = $t->{cy};
    $E->{cx}     = $t->{cx};
    $E->{top}    = $t->{top};
    $E->{left}   = $t->{left} // 0;
    $E->{want_x} = $t->{want_x};

    clamp_cursor($E);
    ensure_cursor_visible($E);
    return 1;
}

sub _line_len { my ($E) = @_; return length($E->{lines}[$E->{cy}]); }

sub clamp_cursor {
    my ($E) = @_;
    $E->{cy} = 0 if $E->{cy} < 0;
    my $maxy = @{$E->{lines}} - 1;
    $E->{cy} = $maxy if $E->{cy} > $maxy;

    $E->{cx} = 0 if $E->{cx} < 0;
    my $len = length($E->{lines}[$E->{cy}]);
    $E->{cx} = $len if $E->{cx} > $len;

    $E->{top}  = 0 if $E->{top} < 0;
    $E->{left} = 0 if ($E->{left} // 0) < 0;
    return;
}

sub ensure_cursor_visible {
    my ($E)      = @_;
    my $reserved = $E->{reserved_rows} // 0;
    my $text_h   = ($E->{rows} // 24) - 1 - $reserved;
    $text_h = 1 if $text_h < 1;

    if ($E->{cy} < $E->{top}) {
        $E->{top} = $E->{cy};
    }
    elsif ($E->{cy} >= $E->{top} + $text_h) {
        $E->{top} = $E->{cy} - $text_h + 1;
    }

    my $max_top = @{$E->{lines}} - $text_h;
    $max_top = 0 if $max_top < 0;

    $E->{top} = 0        if $E->{top} < 0;
    $E->{top} = $max_top if $E->{top} > $max_top;

    # Horizontal scrolling (simple char-based).
    my $text_w = ($E->{cols} // 80) - 1;    # avoid full-width prints
    $text_w = 1 if $text_w < 1;

    my $left = $E->{left} // 0;
    if ($E->{cx} < $left) {
        $left = $E->{cx};
    }
    elsif ($E->{cx} >= $left + $text_w) {
        $left = $E->{cx} - $text_w + 1;
    }
    $left = 0 if $left < 0;
    $E->{left} = $left;
    return;
}

sub _snapshot_state {
    my ($E) = @_;
    return {
        lines  => [@{$E->{lines}}],
        cx     => $E->{cx},
        cy     => $E->{cy},
        top    => $E->{top},
        left   => $E->{left} // 0,
        want_x => $E->{want_x},
        dirty  => $E->{dirty},
    };
}

sub _push_capped {
    my ($st, $snap, $max) = @_;
    push @$st, $snap;
    shift @$st while @$st > $max;
    return;
}

sub _restore_snapshot {
    my ($E, $U) = @_;

    $E->{lines}  = [@{$U->{lines}}];
    $E->{cx}     = $U->{cx};
    $E->{cy}     = $U->{cy};
    $E->{top}    = $U->{top};
    $E->{left}   = $U->{left} // 0;
    $E->{want_x} = $U->{want_x};
    $E->{dirty}  = $U->{dirty};

    $E->{mode}         = 'NORMAL';
    $E->{pending}      = undef;
    $E->{insert_burst} = 0;

    clamp_cursor($E);
    ensure_cursor_visible($E);
    return;
}

# ---- Undo / redo (snapshot-based, insert burst) ----
sub undo_take {
    my ($E) = @_;
    my $st  = $E->{undo_stack} ||= [];
    my $max = $E->{undo_max} // 200;

    # Any fresh edit invalidates redo history and replace-review hits.
    $E->{redo_stack}         = [];
    $E->{last_replace_hits}  = [];
    $E->{last_replace_nav}   = undef;
    $E->{last_replace_exact} = undef;
    _push_capped($st, _snapshot_state($E), $max);
    return;
}

sub undo_save {
    my ($E) = @_;

    if ($E->{mode} eq 'INSERT') {
        return if $E->{insert_burst};    # coalesce insert session
        undo_take($E);
        $E->{insert_burst} = 1;
    }
    else {
        undo_take($E);
    }
    return;
}

sub undo_restore {
    my ($E)  = @_;
    my $undo = $E->{undo_stack} ||= [];
    return 0 if !@$undo;

    my $redo = $E->{redo_stack} ||= [];
    my $max  = $E->{undo_max} // 200;

    _push_capped($redo, _snapshot_state($E), $max);
    my $U = pop @$undo;
    _restore_snapshot($E, $U);
    $E->{last_replace_nav}   = undef;
    $E->{last_replace_exact} = 0 if @{$E->{last_replace_hits} || []};
    return 1;
}

sub redo_restore {
    my ($E)  = @_;
    my $redo = $E->{redo_stack} ||= [];
    return 0 if !@$redo;

    my $undo = $E->{undo_stack} ||= [];
    my $max  = $E->{undo_max} // 200;

    _push_capped($undo, _snapshot_state($E), $max);
    my $U = pop @$redo;
    _restore_snapshot($E, $U);
    $E->{last_replace_nav}   = undef;
    $E->{last_replace_exact} = 0 if @{$E->{last_replace_hits} || []};
    return 1;
}

# ---- Movement ----
sub _is_word_ch {
    my ($ch) = @_;
    return 0 if !defined $ch || $ch eq '';
    return $ch =~ /\w/ ? 1 : 0;
}

sub move_word_fwd {
    my ($E)   = @_;
    my $lines = $E->{lines};
    my $y     = $E->{cy};
    my $x     = $E->{cx};

    while (1) {
        my $line = $lines->[$y] // '';
        my $len  = length($line);

        # If at/after EOL, go to next line
        if ($x >= $len) {
            return 0 if $y >= $#$lines;
            $y++;
            $x = 0;
            next;
        }

        # If currently on a word char, skip to end of this word
        while ($x < $len && _is_word_ch(substr($line, $x, 1))) {
            $x++;
        }

        # Skip non-word chars to start of next word
        while (1) {
            if ($x >= $len) { last; }
            my $ch = substr($line, $x, 1);
            last if _is_word_ch($ch);
            $x++;
        }

        if ($x < $len) {
            $E->{cy}     = $y;
            $E->{cx}     = $x;
            $E->{want_x} = $x;
            ensure_cursor_visible($E);
            return 1;
        }

        # No word found on this line; go next
        return 0 if $y >= $#$lines;
        $y++;
        $x = 0;
    }
}

sub move_word_back {
    my ($E)   = @_;
    my $lines = $E->{lines};
    my $y     = $E->{cy};
    my $x     = $E->{cx};

    while (1) {
        my $line = $lines->[$y] // '';
        my $len  = length($line);

        # If at BOL, go to previous line end
        if ($x <= 0) {
            return 0 if $y <= 0;
            $y--;
            $line = $lines->[$y] // '';
            $x    = length($line);
            next;
        }

        # Step left once to avoid sticking at current word start
        $x--;

        # Skip non-word chars backward
        while ($x >= 0 && !_is_word_ch(substr($line, $x, 1))) {
            $x--;
        }

        # Now skip word chars backward to find the start
        while ($x >= 0 && _is_word_ch(substr($line, $x, 1))) {
            $x--;
        }

        my $start = $x + 1;
        if (   $start >= 0
            && $start < $len
            && _is_word_ch(substr($line, $start, 1)))
        {
            $E->{cy}     = $y;
            $E->{cx}     = $start;
            $E->{want_x} = $start;
            ensure_cursor_visible($E);
            return 1;
        }

        # No word on this line; go previous
        return 0 if $y <= 0;
        $y--;
        $line = $lines->[$y] // '';
        $x    = length($line);
    }
}

sub move_left {
    my ($E) = @_;
    if ($E->{cx} > 0) {
        $E->{cx}--;
    }
    elsif ($E->{cy} > 0) {
        $E->{cy}--;
        $E->{cx} = length($E->{lines}[$E->{cy}]);
    }
    $E->{want_x} = $E->{cx};
    return;
}

sub move_right {
    my ($E) = @_;
    my $len = _line_len($E);
    if ($E->{cx} < $len) {
        $E->{cx}++;
    }
    elsif ($E->{cy} < @{$E->{lines}} - 1) {
        $E->{cy}++;
        $E->{cx} = 0;
    }
    $E->{want_x} = $E->{cx};
    return;
}

sub move_up {
    my ($E) = @_;
    return if $E->{cy} <= 0;
    $E->{cy}--;
    my $len = _line_len($E);
    my $wx  = $E->{want_x} // $E->{cx};
    $E->{cx} = ($wx < $len) ? $wx : $len;
    return;
}

sub move_down {
    my ($E) = @_;
    return if $E->{cy} >= @{$E->{lines}} - 1;
    $E->{cy}++;
    my $len = _line_len($E);
    my $wx  = $E->{want_x} // $E->{cx};
    $E->{cx} = ($wx < $len) ? $wx : $len;
    return;
}

sub move_bol { my ($E) = @_; $E->{cx} = 0; $E->{want_x} = 0; return; }

sub move_eol {
    my ($E) = @_;
    $E->{cx}     = _line_len($E);
    $E->{want_x} = $E->{cx};
    return;
}

sub goto_bof {
    my ($E) = @_;
    $E->{cy}     = 0;
    $E->{cx}     = 0;
    $E->{want_x} = 0;
    $E->{top}    = 0;
    return;
}

sub goto_eof {
    my ($E) = @_;
    $E->{cy}     = @{$E->{lines}} - 1;
    $E->{cx}     = 0;
    $E->{want_x} = 0;
    return;
}

sub match_bracket {
    my ($E) = @_;

    my $line = $E->{lines}[$E->{cy}] // '';
    my $ch   = substr($line, $E->{cx}, 1);

    my %open_to_close = ('(' => ')', '[' => ']', '{' => '}', '<' => '>');
    my %close_to_open = (')' => '(', ']' => '[', '}' => '{', '>' => '<');

    if (exists $open_to_close{$ch}) {

        # Search forward for matching closer
        my $target = $open_to_close{$ch};
        my $depth  = 1;
        my $y      = $E->{cy};
        my $x      = $E->{cx} + 1;

        while ($y < @{$E->{lines}}) {
            my $ln = $E->{lines}[$y] // '';
            while ($x < length($ln)) {
                my $c = substr($ln, $x, 1);
                if ($c eq $ch) {
                    $depth++;
                }
                elsif ($c eq $target) {
                    $depth--;
                    if ($depth == 0) {
                        $E->{cy}     = $y;
                        $E->{cx}     = $x;
                        $E->{want_x} = $x;
                        ensure_cursor_visible($E);
                        return 1;
                    }
                }
                $x++;
            }
            $y++;
            $x = 0;
        }
        return 0;    # No match found
    }
    elsif (exists $close_to_open{$ch}) {

        # Search backward for matching opener
        my $target = $close_to_open{$ch};
        my $depth  = 1;
        my $y      = $E->{cy};
        my $x      = $E->{cx} - 1;

        while ($y >= 0) {
            my $ln = $E->{lines}[$y] // '';
            while ($x >= 0) {
                my $c = substr($ln, $x, 1);
                if ($c eq $ch) {
                    $depth++;
                }
                elsif ($c eq $target) {
                    $depth--;
                    if ($depth == 0) {
                        $E->{cy}     = $y;
                        $E->{cx}     = $x;
                        $E->{want_x} = $x;
                        ensure_cursor_visible($E);
                        return 1;
                    }
                }
                $x--;
            }
            $y--;
            $x = ($y >= 0) ? length($E->{lines}[$y] // '') - 1 : -1;
        }
        return 0;    # No match found
    }

    return 0;        # Not on a bracket
}

sub page_down {
    my ($E) = @_;
    my $h = ($E->{rows} // 24) - 1;
    $h = 1 if $h < 1;
    $E->{cy} += $h;
    my $maxy = @{$E->{lines}} - 1;
    $E->{cy} = $maxy if $E->{cy} > $maxy;
    my $len = _line_len($E);
    my $wx  = $E->{want_x} // $E->{cx};
    $E->{cx} = ($wx < $len) ? $wx : $len;
    ensure_cursor_visible($E);
    return;
}

sub page_up {
    my ($E) = @_;
    my $h = ($E->{rows} // 24) - 1;
    $h = 1 if $h < 1;
    $E->{cy} -= $h;
    $E->{cy} = 0 if $E->{cy} < 0;
    my $len = _line_len($E);
    my $wx  = $E->{want_x} // $E->{cx};
    $E->{cx} = ($wx < $len) ? $wx : $len;
    ensure_cursor_visible($E);
    return;
}

# ---- Insert/Editing primitives ----
sub enter_insert {
    my ($E, $where) = @_;
    $E->{pending}      = undef;
    $E->{insert_burst} = 0;
    if (($where // '') eq 'after') {
        my $len = _line_len($E);
        $E->{cx}++ if $E->{cx} < $len;
    }
    $E->{mode} = 'INSERT';
    return;
}

sub leave_insert {
    my ($E) = @_;
    $E->{mode}         = 'NORMAL';
    $E->{pending}      = undef;
    $E->{insert_burst} = 0;
    return;
}

sub insert_char {
    my ($E, $ch) = @_;
    my $line = $E->{lines}[$E->{cy}];
    substr($line, $E->{cx}, 0) = $ch;
    $E->{lines}[$E->{cy}] = $line;
    $E->{cx}++;
    $E->{want_x} = $E->{cx};
    $E->{dirty}  = 1;
    return;
}

sub insert_newline {
    my ($E)   = @_;
    my $line  = $E->{lines}[$E->{cy}];
    my $left  = substr($line, 0, $E->{cx});
    my $right = substr($line, $E->{cx});
    $E->{lines}[$E->{cy}] = $left;
    splice @{$E->{lines}}, $E->{cy} + 1, 0, $right;
    $E->{cy}++;
    $E->{cx}     = 0;
    $E->{want_x} = 0;
    $E->{dirty}  = 1;
    return;
}

sub backspace {
    my ($E) = @_;
    return if $E->{cy} == 0 && $E->{cx} == 0;

    if ($E->{cx} > 0) {
        my $line = $E->{lines}[$E->{cy}];
        substr($line, $E->{cx} - 1, 1) = '';
        $E->{lines}[$E->{cy}] = $line;
        $E->{cx}--;
    }
    else {
        my $prev     = $E->{lines}[$E->{cy} - 1];
        my $cur      = $E->{lines}[$E->{cy}];
        my $prev_len = length($prev);
        $E->{lines}[$E->{cy} - 1] = $prev . $cur;
        splice @{$E->{lines}}, $E->{cy}, 1;
        $E->{cy}--;
        $E->{cx} = $prev_len;
    }
    $E->{want_x} = $E->{cx};
    $E->{dirty}  = 1;
    return;
}

sub delete_char_under {
    my ($E) = @_;
    my $line = $E->{lines}[$E->{cy}];
    return 0 if $E->{cx} >= length($line);
    substr($line, $E->{cx}, 1) = '';
    $E->{lines}[$E->{cy}] = $line;
    $E->{dirty} = 1;
    return 1;
}

sub replace_char_under {
    my ($E, $ch) = @_;
    my $line = $E->{lines}[$E->{cy}];
    return 0 if $E->{cx} >= length($line);    # at/after EOL: no-op like vim
    substr($line, $E->{cx}, 1) = $ch;
    $E->{lines}[$E->{cy}] = $line;
    $E->{want_x}          = $E->{cx};
    $E->{dirty}           = 1;
    return 1;
}

sub delete_word_fwd {
    my ($E)  = @_;
    my $cy   = $E->{cy};
    my $cx   = $E->{cx};
    my $line = $E->{lines}[$cy] // '';
    my $len  = length($line);

    # At end of last line - nothing to delete
    if ($cx >= $len && $cy >= @{$E->{lines}} - 1) {
        return 0;
    }

    # If at end of line, join with next line and delete first word there
    if ($cx >= $len) {

        # Join with next line
        my $next = $E->{lines}[$cy + 1] // '';
        $E->{lines}[$cy] = $line . $next;
        splice @{$E->{lines}}, $cy + 1, 1;
        $line = $E->{lines}[$cy];
        $len  = length($line);

        # Now delete forward from cx
    }

    my $start = $cx;
    my $pos   = $cx;

    # Determine what kind of character we're starting on
    my $ch = substr($line, $pos, 1);

    if ($ch =~ /\s/) {

        # Skip whitespace, then delete the next word/punctuation
        while ($pos < $len && substr($line, $pos, 1) =~ /\s/) {
            $pos++;
        }

        # Now delete whatever comes next (word or punctuation)
        if ($pos < $len) {
            my $next_ch = substr($line, $pos, 1);
            if (_is_word_ch($next_ch)) {
                while ($pos < $len && _is_word_ch(substr($line, $pos, 1))) {
                    $pos++;
                }
            }
            else {
                # Punctuation - delete run of non-word, non-space
                while ($pos < $len
                    && !_is_word_ch(substr($line, $pos, 1))
                    && substr($line, $pos, 1) !~ /\s/)
                {
                    $pos++;
                }
            }
        }
    }
    elsif (_is_word_ch($ch)) {

        # Skip word characters
        while ($pos < $len && _is_word_ch(substr($line, $pos, 1))) {
            $pos++;
        }

        # Also consume trailing whitespace
        while ($pos < $len && substr($line, $pos, 1) =~ /\s/) {
            $pos++;
        }
    }
    else {
        # Punctuation - delete run of non-word, non-space chars
        while ($pos < $len
            && !_is_word_ch(substr($line, $pos, 1))
            && substr($line, $pos, 1) !~ /\s/)
        {
            $pos++;
        }

        # Also consume trailing whitespace
        while ($pos < $len && substr($line, $pos, 1) =~ /\s/) {
            $pos++;
        }
    }

    return 0 if $pos == $start;    # Nothing to delete

    substr($line, $start, $pos - $start, '');
    $E->{lines}[$cy] = $line;
    $E->{cx}         = $start;
    $E->{want_x}     = $start;
    $E->{dirty}      = 1;

    clamp_cursor($E);
    return 1;
}

sub delete_word_back {
    my ($E) = @_;
    my $cy  = $E->{cy};
    my $cx  = $E->{cx};

    # At start of first line - nothing to delete
    if ($cx == 0 && $cy == 0) {
        return 0;
    }

    my $line = $E->{lines}[$cy] // '';

    # If at start of line, join with previous line
    if ($cx == 0) {
        my $prev     = $E->{lines}[$cy - 1] // '';
        my $prev_len = length($prev);
        $E->{lines}[$cy - 1] = $prev . $line;
        splice @{$E->{lines}}, $cy, 1;
        $cy--;
        $E->{cy} = $cy;
        $line    = $E->{lines}[$cy];
        $cx      = $prev_len;

        # Now delete backward from cx
    }

    my $end = $cx;
    my $pos = $cx;

    # Look at character before cursor
    my $ch = $pos > 0 ? substr($line, $pos - 1, 1) : '';

    if ($ch =~ /\s/) {

        # Skip whitespace backward
        while ($pos > 0 && substr($line, $pos - 1, 1) =~ /\s/) {
            $pos--;
        }

        # Now delete whatever comes before (word or punctuation)
        if ($pos > 0) {
            my $prev_ch = substr($line, $pos - 1, 1);
            if (_is_word_ch($prev_ch)) {
                while ($pos > 0 && _is_word_ch(substr($line, $pos - 1, 1))) {
                    $pos--;
                }
            }
            else {
                # Punctuation - delete run of non-word, non-space
                while ($pos > 0
                    && !_is_word_ch(substr($line, $pos - 1, 1))
                    && substr($line, $pos - 1, 1) !~ /\s/)
                {
                    $pos--;
                }
            }
        }
    }
    elsif (_is_word_ch($ch)) {

        # Skip word characters backward
        while ($pos > 0 && _is_word_ch(substr($line, $pos - 1, 1))) {
            $pos--;
        }
    }
    else {
        # Punctuation - delete run of non-word, non-space chars backward
        while ($pos > 0
            && !_is_word_ch(substr($line, $pos - 1, 1))
            && substr($line, $pos - 1, 1) !~ /\s/)
        {
            $pos--;
        }
    }

    return 0 if $pos == $end;    # Nothing to delete

    substr($line, $pos, $end - $pos, '');
    $E->{lines}[$cy] = $line;
    $E->{cx}         = $pos;
    $E->{want_x}     = $pos;
    $E->{dirty}      = 1;

    clamp_cursor($E);
    return 1;
}

sub yank_line {
    my ($E) = @_;
    $E->{yank_line} = $E->{lines}[$E->{cy}];
    $E->{yank_kind} = 'line';
    $E->{has_yank}  = 1;
    _clipboard_copy($E->{yank_line});
    return;
}

sub delete_line {
    my ($E) = @_;
    yank_line($E);
    splice @{$E->{lines}}, $E->{cy}, 1;

    if (!@{$E->{lines}}) {
        $E->{lines} = [''];
        $E->{cy}    = 0;
        $E->{cx}    = 0;
    }
    else {
        $E->{cy} = @{$E->{lines}} - 1 if $E->{cy} > @{$E->{lines}} - 1;
        my $len = _line_len($E);
        $E->{cx} = $len if $E->{cx} > $len;
    }
    $E->{want_x} = $E->{cx};
    $E->{dirty}  = 1;
    return;
}

sub insert_text_at_cursor {
    my ($E, $txt) = @_;
    return 0 if !defined($txt) || $txt eq '';

    my @parts = split /\n/, $txt, -1;    # keep trailing empty

    my $cy = $E->{cy};
    my $cx = $E->{cx};

    my $line  = $E->{lines}[$cy] // '';
    my $left  = substr($line, 0, $cx);
    my $right = substr($line, $cx);

    if (@parts <= 1) {

        # single-line insert
        my $ins = @parts ? $parts[0] : '';
        $E->{lines}[$cy] = $left . $ins . $right;
        $E->{cx}         = $cx + length($ins);
        $E->{want_x}     = $E->{cx};
        $E->{dirty}      = 1;
        ensure_cursor_visible($E);
        return length($ins);
    }

    # multi-line insert
    my $first = shift @parts;
    my $last  = pop @parts;

    my @new = ($left . $first, @parts, $last . $right);
    splice @{$E->{lines}}, $cy, 1, @new;

    $E->{cy}     = $cy + $#new;
    $E->{cx}     = length($last);
    $E->{want_x} = $E->{cx};
    $E->{dirty}  = 1;
    ensure_cursor_visible($E);
    return scalar(@new);
}

sub paste_lines_below {
    my ($E, $count) = @_;
    return 0   if !$E->{has_yank};
    $count = 1 if !defined($count) || $count < 1;

    # Charwise paste: insert yank_text at cursor (minimal, useful behavior)
    if (($E->{yank_kind} // '') eq 'char') {
        my $txt = $E->{yank_text} // '';
        return 0 if $txt eq '';

        for (1 .. $count) {
            insert_text_at_cursor($E, $txt);
        }
        return length($txt) * $count;    # nonzero => success
    }

    # Linewise paste (existing behavior)
    my @block
      = (    ($E->{yank_kind} // '') eq 'line'
          && $E->{yank_lines}
          && @{$E->{yank_lines}})
      ? @{$E->{yank_lines}}
      : ($E->{yank_line} // '');

    my @to_insert;
    for (1 .. $count) {
        push @to_insert, @block;
    }

    splice @{$E->{lines}}, $E->{cy} + 1, 0, @to_insert;

    $E->{cy}++;
    $E->{cx}     = 0;
    $E->{want_x} = 0;
    $E->{dirty}  = 1;

    return scalar(@to_insert);
}

sub open_line_below {
    my ($E) = @_;
    splice @{$E->{lines}}, $E->{cy} + 1, 0, '';
    $E->{cy}++;
    $E->{cx}     = 0;
    $E->{want_x} = 0;
    $E->{dirty}  = 1;
    enter_insert($E, 'before');
    return;
}

sub open_line_above {
    my ($E) = @_;
    splice @{$E->{lines}}, $E->{cy}, 0, '';
    $E->{cx}     = 0;
    $E->{want_x} = 0;
    $E->{dirty}  = 1;
    enter_insert($E, 'before');
    return;
}

sub join_line {
    my ($E) = @_;
    my $cy = $E->{cy};

    # Can't join if on the last line
    return 0 if $cy >= @{$E->{lines}} - 1;

    my $cur  = $E->{lines}[$cy];
    my $next = $E->{lines}[$cy + 1];

    # Strip leading whitespace from the next line (vim behavior)
    $next =~ s/^\s+//;

    # Remember join point for cursor placement
    my $join_point = length($cur);

    # Add a space separator if both lines are non-empty
    my $sep = ($cur ne '' && $next ne '') ? ' ' : '';

    $E->{lines}[$cy] = $cur . $sep . $next;
    splice @{$E->{lines}}, $cy + 1, 1;

    $E->{cx}     = $join_point;
    $E->{want_x} = $join_point;
    $E->{dirty}  = 1;

    return 1;
}

# ---- Search (literal, no wrap) ----
sub search_from {
    my ($E, $pat, %opt) = @_;
    return 0 if !defined($pat) || $pat eq '';

    my $start_after = $opt{start_after_cursor} // 1;

    my $cy = $E->{cy};
    my $cx = $E->{cx} + ($start_after ? 1 : 0);

    my $line = $E->{lines}[$cy];
    my $pos  = index($line, $pat, $cx);
    if ($pos >= 0) {
        $E->{cy}     = $cy;
        $E->{cx}     = $pos;
        $E->{want_x} = $pos;
        return 1;
    }

    for (my $i = $cy + 1; $i < @{$E->{lines}}; $i++) {
        my $p = index($E->{lines}[$i], $pat, 0);
        if ($p >= 0) {
            $E->{cy}     = $i;
            $E->{cx}     = $p;
            $E->{want_x} = $p;
            return 1;
        }
    }
    return 0;
}

sub search_backward_from {
    my ($E, $pat, %opt) = @_;
    return 0 if !defined($pat) || $pat eq '';

    my $start_before = $opt{start_before_cursor} // 1;

    my $cy = $E->{cy};
    my $cx = $E->{cx} - ($start_before ? 1 : 0);
    $cx = length($E->{lines}[$cy]) if $cx > length($E->{lines}[$cy]);

    my $line = $E->{lines}[$cy];
    my $pos  = rindex($line, $pat, $cx);
    if ($pos >= 0) {
        $E->{cy}     = $cy;
        $E->{cx}     = $pos;
        $E->{want_x} = $pos;
        return 1;
    }

    for (my $i = $cy - 1; $i >= 0; $i--) {
        my $p = rindex($E->{lines}[$i], $pat);
        if ($p >= 0) {
            $E->{cy}     = $i;
            $E->{cx}     = $p;
            $E->{want_x} = $p;
            return 1;
        }
    }
    return 0;
}

sub set_last_search {
    my ($E, $pat, $dir) = @_;
    $E->{last_search}     = $pat;
    $E->{has_search}      = 1;
    $E->{last_search_dir} = ($dir && $dir < 0) ? -1 : 1;
    return;
}

sub search_next {
    my ($E) = @_;
    return 0 if !$E->{has_search};

    my $pat = $E->{last_search};
    my $dir = $E->{last_search_dir} // 1;

    if ($dir == -1) {

        # backward
        return 1 if search_backward_from($E, $pat, start_before_cursor => 1);

        # wrap: try from EOF
        my ($save_cy, $save_cx, $save_wx)
          = ($E->{cy}, $E->{cx}, $E->{want_x});
        Rune::Core::goto_eof($E);
        $E->{cx}     = length($E->{lines}[$E->{cy}] // '');
        $E->{want_x} = $E->{cx};

        my $ok = search_backward_from($E, $pat, start_before_cursor => 1);
        if (!$ok) {
            ($E->{cy}, $E->{cx}, $E->{want_x})
              = ($save_cy, $save_cx, $save_wx);
        }
        return $ok ? 2 : 0;    # 2 = found after wrap
    }

    # forward
    return 1 if search_from($E, $pat, start_after_cursor => 1);

    # wrap: try from BOF
    my ($save_cy, $save_cx, $save_wx) = ($E->{cy}, $E->{cx}, $E->{want_x});
    Rune::Core::goto_bof($E);
    $E->{cx}     = 0;
    $E->{want_x} = 0;

    my $ok = search_from($E, $pat, start_after_cursor => 0);   # include col 0

    if (!$ok) {
        ($E->{cy}, $E->{cx}, $E->{want_x}) = ($save_cy, $save_cx, $save_wx);
    }
    return $ok ? 2 : 0;
}

# ============================
# App/UI section (rune)
# ============================
package RUNE;
use strict;
use warnings;
use Term::ReadKey qw(ReadMode ReadKey GetTerminalSize);
use Time::HiRes   qw(time);
use Fcntl         qw(F_GETFL F_SETFL O_NONBLOCK);
use Errno         qw(EAGAIN EWOULDBLOCK);
use POSIX         qw(WNOHANG setsid);

sub _parse_startup_location {
    my ($spec) = @_;
    return if !defined $spec;
    return if $spec !~ /^\+(\d+)(?::(\d+))?$/;

    my ($line, $col) = ($1, defined $2 ? $2 : 1);
    $line = 1 if $line < 1;
    $col  = 1 if $col < 1;

    return {cy => $line - 1, cx => $col - 1};
}

sub _apply_startup_location {
    my ($E, $spec) = @_;
    my $loc = _parse_startup_location($spec) or return;

    $E->{cy}     = $loc->{cy};
    $E->{cx}     = $loc->{cx};
    $E->{want_x} = $E->{cx};
    Rune::Core::clamp_cursor($E);
    Rune::Core::ensure_cursor_visible($E);
    return;
}

sub _parse_argv_queue {
    my (@argv) = @_;

    my @queue;
    my $startup_loc;
    my $repl_cmd;

    while (@argv) {
        my $arg = shift @argv;
        if ($arg eq '--repl') {
            return (undef, "missing command after --repl") if !@argv;
            $repl_cmd = shift @argv;
            return (undef, "empty command after --repl")
              if !defined($repl_cmd) || $repl_cmd eq '';
            next;
        }
        if ($arg =~ /\A--repl=(.*)\z/) {
            $repl_cmd = $1;
            return (undef, "empty command after --repl")
              if !defined($repl_cmd) || $repl_cmd eq '';
            next;
        }

        if (_parse_startup_location($arg)) {
            return (undef, "missing file after startup location")
              if defined $startup_loc;
            $startup_loc = $arg;
            next;
        }

        push @queue, {filename => $arg, startup_loc => $startup_loc};
        $startup_loc = undef;
    }

    if (defined $startup_loc) {
        return (undef,
            @queue
            ? "startup location must come before the filename"
            : "missing file after startup location");
    }

    @queue = ({filename => '', startup_loc => undef}) if !@queue;

    return (\@queue, undef, {repl_cmd => $repl_cmd});
}

sub _usage_error {
    my ($msg) = @_;
    warn "rune: $msg\n";
    warn "usage: rune.pl [--repl CMD] [+LINE[:COL]] [FILE ...]\n";
    return 2;
}

sub _build_state_for_entry {
    my ($entry, $index, $total, $opt) = @_;
    my $filename = $entry->{filename} // '';

    my $lines = load_file($filename);
    my $E     = Rune::Core::mk_state(
        lines       => $lines,
        filename    => $filename,
        queue_index => $index,
        queue_total => $total,
        repl_cmd    => $opt->{repl_cmd},
    );
    _apply_startup_location($E, $entry->{startup_loc});
    return $E;
}

sub _run_file_queue {
    my ($queue, $opt) = @_;
    $opt ||= {};
    my $total = scalar @$queue;
    for my $index (0 .. $#$queue) {
        my $E
          = _build_state_for_entry($queue->[$index], $index, $total, $opt);
        event_loop($E);
        last if $E->{quit_all};
    }
    return;
}

sub main {
    my ($queue, $parse_err, $opt) = _parse_argv_queue(@_);
    return _usage_error($parse_err) if defined $parse_err;

    term_enter_raw();
    my $ok = eval {
        _run_file_queue($queue, $opt);
        1;
    };
    my $err = $@;

    term_leave_raw();
    die $err if !$ok;
    return 0;
}

sub repl_append {
    my ($E, $text) = @_;
    return if !defined($text) || $text eq '';

    $text =~ s/\r\n/\n/g;
    $text =~ s/\r/\n/g;
    $text =~ s/\e\[[0-?]*[ -\/]*[@-~]//g;

    my $lines = $E->{repl_transcript} ||= [''];
    my @parts = split /\n/, $text, -1;
    $lines->[-1] .= shift @parts if @parts;
    push @$lines, @parts;

    my $max = $E->{repl_max_lines} // 200;
    splice @$lines, 0, @$lines - $max if @$lines > $max;
    return;
}

sub _repl_set_nonblocking {
    my ($fh) = @_;
    my $flags = fcntl($fh, F_GETFL, 0);
    return 0 if !defined $flags;
    return fcntl($fh, F_SETFL, $flags | O_NONBLOCK) ? 1 : 0;
}

sub repl_start {
    my ($E) = @_;
    return 1 if $E->{repl_running} && $E->{repl_fh};

    my $cmd = $E->{repl_cmd};
    if (!defined($cmd) || $cmd eq '') {
        set_status($E, "no REPL configured");
        return 0;
    }

    my $ok = eval { require IO::Pty; 1 };
    if (!$ok) {
        set_status($E, "REPL requires IO::Pty / IO::Tty");
        return 0;
    }

    my $pty = eval { IO::Pty->new };
    if (!$pty) {
        set_status($E, "could not start REPL");
        return 0;
    }

    my $pid = fork();
    if (!defined $pid) {
        set_status($E, "could not fork REPL");
        return 0;
    }

    if ($pid == 0) {
        eval { setsid(); };
        my $slave = $pty->slave;
        open STDIN,  '<&', $slave or exit 127;
        open STDOUT, '>&', $slave or exit 127;
        open STDERR, '>&', $slave or exit 127;
        close $pty;
        close $slave;

        my $shell = $ENV{SHELL} || '/bin/sh';
        exec $shell, '-lc', $cmd or do {
            print STDERR "exec failed: $!\n";
            exit 127;
        };
    }

    eval { $pty->close_slave; };
    _repl_set_nonblocking($pty);

    $E->{repl_fh}      = $pty;
    $E->{repl_pid}     = $pid;
    $E->{repl_running} = 1;
    $E->{repl_visible} = 1;
    repl_append($E, "[REPL started: $cmd]\n");
    return 1;
}

sub repl_mark_dead {
    my ($E, $msg) = @_;
    close $E->{repl_fh} if $E->{repl_fh};
    if ($E->{repl_pid}) {
        my $done = waitpid($E->{repl_pid}, WNOHANG);
        if ($done == 0) {
            kill 'TERM', $E->{repl_pid};
            waitpid($E->{repl_pid}, 0);
        }
    }
    delete $E->{repl_fh};
    delete $E->{repl_pid};
    $E->{repl_running} = 0;
    repl_append($E, $msg . "\n") if defined($msg) && $msg ne '';
    return;
}

sub repl_shutdown {
    my ($E) = @_;
    return if !$E->{repl_fh} && !$E->{repl_pid};

    close $E->{repl_fh} if $E->{repl_fh};
    if ($E->{repl_pid}) {
        my $done = waitpid($E->{repl_pid}, WNOHANG);
        if (!$done) {
            kill 'TERM', $E->{repl_pid};
            waitpid($E->{repl_pid}, 0);
        }
    }
    delete $E->{repl_fh};
    delete $E->{repl_pid};
    $E->{repl_running} = 0;
    return;
}

sub repl_poll {
    my ($E) = @_;
    return if !$E->{repl_fh};

    my $fh = $E->{repl_fh};
    for (1 .. 16) {
        my $buf = '';
        my $n   = sysread($fh, $buf, 4096);
        if (defined $n) {
            if ($n == 0) {
                repl_mark_dead($E, "[REPL exited]");
                last;
            }
            repl_append($E, $buf);
            next;
        }
        last if $! == EAGAIN || $! == EWOULDBLOCK;
        repl_mark_dead($E, "[REPL read failed: $!]");
        last;
    }

    if ($E->{repl_pid}) {
        my $done = waitpid($E->{repl_pid}, WNOHANG);
        repl_mark_dead($E, "[REPL exited]") if $done && $done > 0;
    }
    return;
}

sub event_loop {
    my ($E) = @_;
    term_update_size($E);
    Rune::Core::ensure_cursor_visible($E);

    while (!$E->{quit}) {
        maybe_clear_status($E);
        repl_poll($E);
        render($E);

        my $timeout = $E->{repl_running} ? 0.05 : 0;
        my $input   = read_input_event($E, timeout => $timeout);
        next if ($input->{type} // '') eq 'none';
        dispatch_input($E, $input);

        Rune::Core::clamp_cursor($E);
        Rune::Core::ensure_cursor_visible($E);
    }
    repl_shutdown($E);
    return;
}

# ---- Terminal mode ----
sub term_enter_raw {
    ReadMode('raw');
    print "\e[?7l";       # disable auto-wrap
    print "\e[?2004h";    # enable bracketed paste
    print "\e[?25h";      # ensure cursor visible
    print "\e[2J\e[H";    # clear + home
    $| = 1;
    return;
}

sub term_leave_raw {
    print "\e[0m";
    print "\e[?2004l";    # disable bracketed paste
    print "\e[?7h";       # re-enable auto-wrap
    print "\e[?25h";      # show cursor
    print "\e[2J\e[H";    # clear
    ReadMode('restore');
    return;
}

sub term_update_size {
    my ($E) = @_;
    my ($cols, $rows) = GetTerminalSize();
    $cols ||= 80;
    $rows ||= 24;
    $rows      = 2  if $rows < 2;
    $cols      = 20 if $cols < 20;
    $E->{cols} = $cols;
    $E->{rows} = $rows;
    return;
}

# ---- Tab expander helpers (for editing Makefiles, etc.) ----
sub _viscol_upto {
    my ($s, $upto, $tabstop) = @_;
    $tabstop ||= 8;
    $upto = 0          if $upto < 0;
    $upto = length($s) if $upto > length($s);

    my $col = 0;
    for (my $i = 0; $i < $upto; $i++) {
        my $ch = substr($s, $i, 1);
        if ($ch eq "\t") {
            my $n = $tabstop - ($col % $tabstop);
            $col += $n;
        }
        else {
            $col++;
        }
    }
    return $col;
}

sub _expand_tabs_for_display {
    my ($s, $tabstop, $max_cols) = @_;
    $tabstop ||= 8;

    my $out = '';
    my $col = 0;

    for (my $i = 0; $i < length($s); $i++) {
        my $ch = substr($s, $i, 1);
        if ($ch eq "\t") {
            my $n = $tabstop - ($col % $tabstop);
            last if defined($max_cols) && $col >= $max_cols;
            if (defined($max_cols) && $col + $n > $max_cols) {
                $n = $max_cols - $col;
            }
            $out .= ' ' x $n;
            $col += $n;
        }
        else {
            last if defined($max_cols) && $col >= $max_cols;
            $out .= $ch;
            $col++;
        }
        last if defined($max_cols) && $col >= $max_cols;
    }

    return $out;
}

# ---- Rendering (full redraw) ----

sub repl_pane_height {
    my ($E) = @_;
    return 0 if !$E->{repl_visible};

    my $rows = $E->{rows} // 24;
    return 0 if $rows < 5;

    my $h = int($rows / 3);
    $h = 2 if $h < 2;
    my $max = $rows - 2;
    $h = $max if $h > $max;
    return $h < 1 ? 0 : $h;
}

sub render_repl_pane {
    my ($E, $start_row, $height, $safe_cols) = @_;
    return if $height <= 0;

    my $cols = $E->{cols};
    my $cmd  = $E->{repl_cmd} // '';
    my $head = " REPL";
    if ($E->{repl_visible} && !$E->{repl_running}) {
        $head .= " (stopped)";
    }
    $head .= ": $cmd" if $cmd ne '';
    $head = substr($head, 0, $safe_cols);

    print "\e[${start_row};1H";
    print "\e[7m$head";
    print ' ' x ($safe_cols - length($head)) if length($head) < $safe_cols;
    print "\e[0m\e[K";

    my $lines  = $E->{repl_transcript} || [];
    my $body_h = $height - 1;
    my $first  = @$lines > $body_h ? @$lines - $body_h : 0;
    for my $i (0 .. $body_h - 1) {
        my $line = $lines->[$first + $i] // '';
        $line = substr($line, 0, $safe_cols);
        my $r = $start_row + 1 + $i;
        print "\e[${r};1H$line\e[K";
    }
    return;
}

sub render {
    my ($E) = @_;
    term_update_size($E);
    $E->{reserved_rows} = repl_pane_height($E);
    Rune::Core::ensure_cursor_visible($E);    # handle resize + left scroll

    my $cols   = $E->{cols};
    my $rows   = $E->{rows};
    my $pane_h = $E->{reserved_rows};
    my $text_h = $rows - 1 - $pane_h;
    $text_h = 1 if $text_h < 1;
    my $safe_cols = $cols > 1 ? ($cols - 1) : 1;    # avoid full-width prints

    my $tabstop = 8;

    # Redraw in-place without emitting newlines (prevents scrollback spam)
    print "\e[H";                                   # home (1,1)

    my $left = $E->{left} // 0;

    for (my $sr = 0; $sr < $text_h; $sr++) {
        my $i = $E->{top} + $sr;
        my $out;
        if ($i > $#{$E->{lines}}) {
            $out = "~";
        }
        else {
            my $line = $E->{lines}[$i];
            if ($left) {
                $out
                  = (length($line) <= $left)
                  ? ''
                  : substr($line, $left, $safe_cols);
            }
            else {
                $out = _expand_tabs_for_display($line, $tabstop, $safe_cols);
            }
        }
        my $r = $sr + 1;               # 1-based row
        print "\e[${r};1H$out\e[K";    # write line, clear rest
    }

    render_repl_pane($E, $text_h + 1, $pane_h, $safe_cols);

    # Status line at bottom row
    print "\e[${rows};1H";
    render_status($E);

    my $crow = ($E->{cy} - $E->{top});
    $crow = 0           if $crow < 0;
    $crow = $text_h - 1 if $crow > $text_h - 1;
    my $line = ($E->{cy} <= $#{$E->{lines}}) ? $E->{lines}[$E->{cy}] : '';

    my $ccol
      = $left ? ($E->{cx} - $left) : _viscol_upto($line, $E->{cx}, $tabstop);
    $ccol = 0 if $ccol < 0;
    my $max_vis = $safe_cols - 1;    # no horizontal scrolling
    $max_vis = 0        if $max_vis < 0;
    $ccol    = $max_vis if $ccol > $max_vis;

    my $r = $crow + 1;
    my $c = $ccol + 1;
    print "\e[${r};${c}H";
    return;
}

sub render_status {
    my ($E) = @_;
    my $cols = $E->{cols};

    my $mode = ($E->{mode} eq 'INSERT') ? '--INSERT--' : '--NORMAL--';
    my $name
      = ($E->{filename} && $E->{filename} ne '')
      ? $E->{filename}
      : '[No Name]';
    my $queue = '';
    if (($E->{queue_total} // 0) > 1 && defined $E->{queue_index}) {
        $queue
          = sprintf(" [%d/%d]", $E->{queue_index} + 1, $E->{queue_total});
    }
    my $mod = $E->{dirty} ? ' [+]' : '';
    my $pos = sprintf("Ln %d, Col %d", $E->{cy} + 1, $E->{cx} + 1);

    my $msg = $E->{status_msg}
      && $E->{status_until} > time() ? $E->{status_msg} : '';
    my $region = '';
    if ($E->{region_active} && $E->{region_anchor} && $E->{region_point}) {
        my ($sy, $sx, $ey, $ex) = Rune::Core::region_bounds($E);
        if (defined $sy) {
            $region = sprintf(" REGION %d:%d-%d:%d",
                $sy + 1, $sx + 1, $ey + 1, $ex + 1);
        }
    }

    my $left = $msg ne '' ? $msg : "$mode$queue $name$mod$region";

    my $line  = $left;
    my $space = $cols - length($pos) - 1;
    $space = 1 if $space < 1;
    if (length($line) > $space) {
        $line = substr($line, 0, $space);
    }
    $line .= ' ' x ($space - length($line));
    $line .= " $pos";
    $line = substr($line, 0, $cols);

    print "\e[K";
    print $line;
    return;
}

# ---- Status messages ----
sub set_status {
    my ($E, $msg, $ttl) = @_;
    $ttl //= 1;
    $E->{status_msg}   = $msg;
    $E->{status_until} = time() + $ttl;
    return;
}

sub maybe_clear_status {
    my ($E) = @_;
    if ($E->{status_msg} && $E->{status_until} && time() > $E->{status_until})
    {
        $E->{status_msg}   = '';
        $E->{status_until} = 0;
    }
    return;
}

# ---- Input decoding ----
sub _read_csi_sequence {
    my $seq = '';
    while (1) {
        my $c = ReadKey(0.01);
        last if !defined $c;
        $seq .= $c;
        last if $c =~ /[A-Za-z~]$/;
        last if length($seq) > 8;
    }
    return $seq;
}

sub _decode_csi_key {
    my ($seq) = @_;
    return '<UP>'    if $seq eq 'A';
    return '<DOWN>'  if $seq eq 'B';
    return '<RIGHT>' if $seq eq 'C';
    return '<LEFT>'  if $seq eq 'D';
    return '<HOME>'  if $seq eq 'H' || $seq eq '1~';
    return '<END>'   if $seq eq 'F' || $seq eq '4~';
    return '<PGUP>'  if $seq eq '5~';
    return '<PGDN>'  if $seq eq '6~';
    return '<ESC>';
}

sub _normalize_paste_text {
    my ($txt) = @_;
    $txt =~ s/\r\n/\n/g;
    $txt =~ s/\r/\n/g;
    return $txt;
}

sub _format_paste_size {
    my ($bytes) = @_;
    $bytes ||= 0;
    return "$bytes B" if $bytes < 1024;

    my $kb = int(($bytes + 1023) / 1024);
    return "$kb KB" if $kb < 1024;

    my $mb = $bytes / (1024 * 1024);
    return sprintf("%.1f MB", $mb);
}

sub _show_paste_progress {
    my ($E, $bytes, $chunks) = @_;
    return if !$E;

    my $dots = '.' x ((($chunks // 1) - 1) % 3 + 1);
    set_status($E, "pasting $dots " . _format_paste_size($bytes), 999999);
    render($E);
    return;
}

sub _read_paste_chunk {
    my $buf = '';

    my $first = ReadKey(0.05);
    return undef if !defined $first;
    $buf .= $first;

    while (length($buf) < 4096) {
        my $c = ReadKey(-1);
        last if !defined $c;
        $buf .= $c;
    }

    return $buf;
}

sub _terminator_overlap_len {
    my ($buf, $end) = @_;
    my $max = length($buf);
    my $lim = length($end) - 1;
    $max = $lim if $max > $lim;

    for (my $len = $max; $len > 0; $len--) {
        return $len if substr($buf, -$len) eq substr($end, 0, $len);
    }
    return 0;
}

sub _read_bracketed_paste {
    my ($E)     = @_;
    my $txt     = '';
    my $end     = "\e[201~";
    my $pending = '';
    my $chunks  = 0;
    my $bytes   = 0;

    while (1) {
        my $chunk = _read_paste_chunk();
        if (!defined $chunk) {
            $txt .= $pending if length $pending;
            last;
        }

        $chunks++;
        $bytes += length($chunk);
        _show_paste_progress($E, $bytes, $chunks);
        $pending .= $chunk;
        my $pos = index($pending, $end);
        if ($pos >= 0) {
            $txt .= substr($pending, 0, $pos);
            last;
        }

        my $keep = _terminator_overlap_len($pending, $end);
        $txt .= substr($pending, 0, length($pending) - $keep, '');
    }

    return _normalize_paste_text($txt);
}

sub read_input_event {
    my ($E, %opt) = @_;
    my $timeout = exists $opt{timeout} ? $opt{timeout} : 0;
    my $ch      = ReadKey($timeout);
    return {type => 'none'} if !defined $ch && exists $opt{timeout};
    return {type => 'key', key => '<ESC>'} if !defined $ch;

    # Escape sequences (arrows, etc.) / lone ESC
    if ($ch eq "\e") {
        my $n = ReadKey(0.01);
        return {type => 'key', key => '<ESC>'} if !defined $n;

        # Meta key sequences (Alt+key sends ESC followed by key)
        if ($n eq 'd') {
            return {type => 'key', key => '<M-d>'};
        }

        if ($n eq '[') {
            my $seq = _read_csi_sequence();
            if ($seq eq '200~') {
                return {type => 'paste', text => _read_bracketed_paste($E)};
            }
            return {type => 'key', key => _decode_csi_key($seq)};
        }
        return {type => 'key', key => '<ESC>'};
    }

    # Enter
    return {type => 'key', key => '<ENTER>'} if $ch eq "\r" || $ch eq "\n";

    # Tab
    return {type => 'key', key => '<TAB>'} if $ch eq "\t";

    # Backspace (DEL or BS)
    return {type => 'key', key => '<BS>'} if $ch eq "\x7f" || $ch eq "\x08";

    # Control keys
    my $o = ord($ch);
    if ($o < 32) {
        return {type => 'key', key => '<C-X>'} if $o == 24;    # ^X
        return {type => 'key', key => '<C-S>'} if $o == 19;    # ^S
        return {type => 'key', key => '<C-R>'} if $o == 18;    # ^R
        return {type => 'key', key => '<C-E>'} if $o == 5;     # ^E
        return {type => 'key', key => '<C-O>'} if $o == 15;    # ^O
        return {type => 'key', key => '<C-Q>'} if $o == 17;    # ^Q
        return {type => 'key', key => '<C-F>'} if $o == 6;     # ^F
        return {type => 'key', key => '<C-B>'} if $o == 2;     # ^B
        return {type => 'key', key => '<C-w>'} if $o == 23;    # ^W
        return {type => 'key', key => '<CTRL>'};
    }

    return {type => 'key', key => $ch};                        # printable
}

sub read_key {
    my $ev = read_input_event();
    return $ev->{type} eq 'key' ? $ev->{key} : '<PASTE>';
}

# ---- Dispatch ----
sub handle_paste {
    my ($E, $txt) = @_;
    return if !defined($txt) || $txt eq '';

    if ($E->{mode} ne 'INSERT') {
        set_status($E, "paste ignored in NORMAL");
        return;
    }

    Rune::Core::undo_save($E);
    Rune::Core::insert_text_at_cursor($E, $txt);
    set_status($E, "pasted " . _format_paste_size(length($txt)));
    return;
}

sub dispatch_input {
    my ($E, $input) = @_;
    if (($input->{type} // '') eq 'paste') {
        handle_paste($E, $input->{text});
        return;
    }
    dispatch_key($E, $input->{key});
    return;
}

sub dispatch_key {
    my ($E, $key) = @_;
    if ($E->{mode} eq 'INSERT') {
        handle_insert($E, $key);
    }
    else {
        handle_normal($E, $key);
    }
    return;
}

sub repl_send_text {
    my ($E, $text) = @_;

    if (!defined($E->{repl_cmd}) || $E->{repl_cmd} eq '') {
        set_status($E, "no REPL configured");
        return 0;
    }

    $text //= '';
    $text .= "\n" if $text !~ /\n\z/;

    return 0 if !repl_start($E);

    my $fh     = $E->{repl_fh};
    my $offset = 0;
    while ($offset < length($text)) {
        my $n = syswrite($fh, $text, length($text) - $offset, $offset);
        if (!defined $n) {
            if ($! == EAGAIN || $! == EWOULDBLOCK) {
                select undef, undef, undef, 0.01;
                next;
            }
            repl_mark_dead($E, "[REPL write failed: $!]");
            set_status($E, "REPL write failed");
            return 0;
        }
        if ($n == 0) {
            repl_mark_dead($E, "[REPL write failed]");
            set_status($E, "REPL write failed");
            return 0;
        }
        $offset += $n;
    }

    $E->{repl_last_sent} = $text;
    return 1;
}

sub send_to_repl {
    my ($E) = @_;

    my $had_region = $E->{region_active} ? 1 : 0;
    my $text
      = $had_region ? Rune::Core::region_text($E) : Rune::Core::line_text($E);
    return 0 if !defined $text;

    my $ok = repl_send_text($E, $text);
    if ($ok) {
        Rune::Core::clear_region($E) if $had_region;
        set_status($E, "sent to REPL");
    }
    return $ok;
}

sub handle_normal {
    my ($E, $key) = @_;

    if ($key eq '<C-E>') {
        send_to_repl($E);
        return;
    }

    # if region marked, delete it
    if ($key eq 'd' && $E->{region_active}) {
        Rune::Core::undo_save($E);
        Rune::Core::delete_region($E);
        set_status($E, "region deleted");
        return;
    }

    # if region marked, copy it
    if ($key eq 'y' && $E->{region_active}) {
        Rune::Core::yank_region($E);
        Rune::Core::clear_region($E);
        set_status($E, "region yanked");
        return;
    }

    # shell command on region (if marked)
    if ($key eq '!' && $E->{region_active}) {
        my $cmd = prompt($E, "!");
        if (!defined($cmd) || $cmd eq '') {
            set_status($E, "cancelled");
            return;
        }
        Rune::Core::undo_save($E);
        my $ok = Rune::Core::shell_on_region($E, $cmd);
        set_status($E, "command failed") if !$ok;
        return;
    }

    # search/replace in region OR bracket matching
    if ($key eq '%') {
        if ($E->{region_active}) {
            my $search = prompt($E, "Replace: ");
            if (!defined($search) || $search eq '') {
                set_status($E, "cancelled");
                return;
            }
            my $replace = prompt($E, "With: ");
            if (!defined($replace)) {
                set_status($E, "cancelled");
                return;
            }
            my $count = Rune::Core::replace_in_region($E, $search, $replace);
            if ($count == 0) {
                set_status($E, "no matches");
            }
            else {
                set_status($E, "$count replaced");
            }
            return;
        }
        else {
            my $ok = Rune::Core::match_bracket($E);
            if (!$ok) {
                set_status($E, "no match");

                # Pop the jump we just pushed since we didn't move
                pop @{$E->{jumpstack}};
            }
            return;
        }
    }

    # operator-pending
    if (defined $E->{pending}) {
        my $p = $E->{pending};
        $E->{pending} = undef;

        if ($p eq 'd') {
            if ($key eq 'd') {
                Rune::Core::undo_save($E);
                Rune::Core::delete_line($E);
                set_status($E, "line deleted");
            }
            else {
                set_status($E, "expected 'd'");
            }
            return;
        }
        elsif ($p eq 'y') {
            if ($key eq 'y') {
                Rune::Core::yank_line($E);
                set_status($E, "line yanked");
            }
            else {
                set_status($E, "expected 'y'");
            }
            return;
        }
        elsif ($p eq 'g') {
            if ($key eq 'g') {
                Rune::Core::push_jump($E);
                Rune::Core::goto_bof($E);
            }
            else {
                set_status($E, "expected 'g'");
            }
            return;
        }
        elsif ($p eq 'r') {

            # vim-style: 'r' takes exactly one following character
            if (length($key) == 1 && ord($key) >= 32) {
                Rune::Core::undo_save($E);
                my $ok = Rune::Core::replace_char_under($E, $key);
                set_status($E, "eol") if !$ok;
            }
            else {
                set_status($E, "expected replacement char");
            }
            return;
        }
        elsif ($p eq ']' || $p eq '[') {
            if ($key eq 'r') {
                my $hits = $E->{last_replace_hits} ||= [];
                if (!@$hits) {
                    set_status($E, "no previous replace");
                    return;
                }
                Rune::Core::push_jump($E);
                my $ok = Rune::Core::goto_replace_hit($E, $p eq ']' ? 1 : -1);
                set_status($E, "wrapped") if $ok == 2;
            }
            else {
                set_status($E, "expected 'r'");
            }
            return;
        }
    }

    # movement (also allow arrows)
    if ($key eq 'w') { Rune::Core::move_word_fwd($E);  return; }
    if ($key eq 'b') { Rune::Core::move_word_back($E); return; }
    if ($key eq 'h' || $key eq '<LEFT>') {
        Rune::Core::move_left($E);
        return;
    }
    if ($key eq 'l' || $key eq '<RIGHT>') {
        Rune::Core::move_right($E);
        return;
    }
    if ($key eq 'j' || $key eq '<DOWN>') {
        Rune::Core::move_down($E);
        return;
    }
    if ($key eq 'k' || $key eq '<UP>') { Rune::Core::move_up($E);  return; }
    if ($key eq '0')                   { Rune::Core::move_bol($E); return; }
    if ($key eq '$')                   { Rune::Core::move_eol($E); return; }
    if ($key eq 'G')                   { Rune::Core::goto_eof($E); return; }
    if ($key eq '<PGDN>' || $key eq '<C-F>' || $key eq ' ') {
        Rune::Core::page_down($E);
        return;
    }
    if ($key eq '<PGUP>' || $key eq '<C-B>' || $key eq '<BS>') {
        Rune::Core::page_up($E);
        return;
    }

    # region marking
    if ($key eq '<C-X>') {
        if ($E->{pending_cx}) {
            $E->{pending_cx} = 0;

            my $lj = $E->{last_jump};
            if (!$lj) { set_status($E, "no previous jump"); return; }

            $E->{region_anchor} = {cy => $lj->{cy}, cx => $lj->{cx}};
            $E->{region_point}  = {cy => $E->{cy},  cx => $E->{cx}};
            $E->{region_active} = 1;

            set_status($E, "region set");
            return;
        }
        $E->{pending_cx} = 1;
        return;
    }
    $E->{pending_cx} = 0;    # clear chord if any other key arrives

    # jumpstack
    if ($key eq '<C-O>') {
        my $ok = Rune::Core::jump_back($E);
        set_status($E, "no older position") if !$ok;
        return;
    }

    # mode switches
    if ($key eq 'i') { Rune::Core::enter_insert($E, 'before'); return; }
    if ($key eq 'a') { Rune::Core::enter_insert($E, 'after');  return; }

    # line opens
    if ($key eq 'o') {
        Rune::Core::undo_save($E);
        Rune::Core::open_line_below($E);
        return;
    }
    if ($key eq 'O') {
        Rune::Core::undo_save($E);
        Rune::Core::open_line_above($E);
        return;
    }

    # Append to end of line (use this all the time)
    if ($key eq 'A') {
        Rune::Core::move_eol($E);
        Rune::Core::enter_insert($E, 'before');
        return;
    }

    # Prepend to beginning of line (use this all the time)
    if ($key eq 'I') {
        Rune::Core::move_bol($E);
        Rune::Core::enter_insert($E, '');
        return;
    }

    # edit
    if ($key eq 'x') {
        Rune::Core::undo_save($E);
        my $ok = Rune::Core::delete_char_under($E);
        set_status($E, "eol") if !$ok;
        return;
    }
    if ($key eq 'u') {
        my $ok = Rune::Core::undo_restore($E);
        if (!$ok) {
            set_status($E, "nothing to undo");
        }
        else {
            my $total = scalar(@{$E->{undo_stack} || []})
              + scalar(@{$E->{redo_stack} || []});
            my $undone = scalar(@{$E->{redo_stack} || []});
            set_status($E, "undo $undone/$total");
        }
        return;
    }
    if ($key eq 'U') {
        my $total = scalar(@{$E->{undo_stack} || []});
        if (!$total) {
            set_status($E, "nothing to undo");
        }
        else {
            my $count = 0;
            $count++ while Rune::Core::undo_restore($E);
            set_status($E, "undo $count/$total");
        }
        return;
    }
    if ($key eq '<C-R>') {
        my $ok = Rune::Core::redo_restore($E);
        if (!$ok) {
            set_status($E, "nothing to redo");
        }
        else {
            my $total = scalar(@{$E->{undo_stack} || []})
              + scalar(@{$E->{redo_stack} || []});
            my $undone = scalar(@{$E->{redo_stack} || []});
            set_status($E, "redo $undone/$total");
        }
        return;
    }
    if ($key eq 'p') {
        Rune::Core::undo_save($E);
        my $ok = Rune::Core::paste_lines_below($E);
        set_status($E, "nothing to paste") if !$ok;
        return;
    }
    if ($key eq 'J') {
        Rune::Core::undo_save($E);
        my $ok = Rune::Core::join_line($E);
        set_status($E, "last line") if !$ok;
        return;
    }
    if ($key eq '<M-d>') {
        Rune::Core::undo_save($E);
        my $ok = Rune::Core::delete_word_fwd($E);
        set_status($E, "end of buffer") if !$ok;
        return;
    }
    if ($key eq '<C-w>') {
        Rune::Core::undo_save($E);
        my $ok = Rune::Core::delete_word_back($E);
        set_status($E, "start of buffer") if !$ok;
        return;
    }

    # operator starts
    if (   $key eq 'd'
        || $key eq 'y'
        || $key eq 'g'
        || $key eq 'r'
        || $key eq '['
        || $key eq ']')
    {
        $E->{pending} = $key;
        return;
    }

    # set mark
    if ($key eq 'm') {
        Rune::Core::push_jump($E);
        set_status($E, "mark pushed");
        return;
    }

    # search
    if ($key eq '/') {
        Rune::Core::push_jump($E);
        do_search_prompt($E);
        return;
    }
    if ($key eq '?') {
        Rune::Core::push_jump($E);
        do_search_backward_prompt($E);
        return;
    }
    if ($key eq 'n') {
        if (!$E->{has_search}) {
            set_status($E, "no previous search");
            return;
        }
        Rune::Core::push_jump($E);
        my $ok = Rune::Core::search_next($E);
        set_status($E, "not found") if !$ok;
        set_status($E, "wrapped")   if $ok == 2;
        return;
    }

    # save / quit
    if ($key eq '<C-S>') {
        my $ok = save_file($E);
        set_status($E, $ok ? "written" : "write failed");
        return;
    }
    if ($key eq 'q')                    { try_quit($E, 0); return; }
    if ($key eq 'Q' || $key eq '<C-Q>') { try_quit($E, 1); return; }

    # redraw
    if ($key eq 'R') {

       # Force a clean redraw (useful if the terminal got visually corrupted).
        print "\e[2J\e[H";
        return;
    }

    # esc: no-op
    return if $key eq '<ESC>' || $key eq '<CTRL>';

    set_status($E, "unknown: $key");
    return;
}

sub handle_insert {
    my ($E, $key) = @_;

    if ($key eq '<ESC>') { Rune::Core::leave_insert($E); return; }

    # INSERT mode (add near top of handle_insert)
    if ($key eq '<C-S>') {
        my $ok = save_file($E);
        set_status($E, "written") if $ok;
        return;
    }

    # allow arrows in insert as movement (nice & small)
    if ($key eq '<LEFT>')  { Rune::Core::move_left($E);  return; }
    if ($key eq '<RIGHT>') { Rune::Core::move_right($E); return; }
    if ($key eq '<UP>')    { Rune::Core::move_up($E);    return; }
    if ($key eq '<DOWN>')  { Rune::Core::move_down($E);  return; }

    if ($key eq '<ENTER>') {
        Rune::Core::undo_save($E);
        Rune::Core::insert_newline($E);
        return;
    }
    if ($key eq '<BS>') {
        Rune::Core::undo_save($E);
        Rune::Core::backspace($E);
        return;
    }
    if ($key eq '<TAB>') {
        Rune::Core::undo_save($E);
        Rune::Core::insert_char($E, "\t");
        return;
    }

    # printable single char
    if (length($key) == 1 && ord($key) >= 32) {
        Rune::Core::undo_save($E);
        Rune::Core::insert_char($E, $key);
        return;
    }

    return;    # ignore
}

# ---- Prompt/search ----
sub do_search_prompt {
    my ($E) = @_;
    my $pat = prompt($E, "/");
    if (!defined $pat) {
        set_status($E, "cancelled");
        return;
    }
    if ($pat eq '') {
        if (!$E->{has_search}) {
            set_status($E, "no previous search");
            return;
        }
        $pat = $E->{last_search};
    }
    Rune::Core::set_last_search($E, $pat);
    my $ok = Rune::Core::search_from($E, $pat, start_after_cursor => 1);
    set_status($E, "not found") if !$ok;
    return;
}

sub do_search_backward_prompt {
    my ($E) = @_;
    my $pat = prompt($E, "?");
    if (!defined $pat) {
        set_status($E, "cancelled");
        return;
    }
    if ($pat eq '') {
        if (!$E->{has_search}) {
            set_status($E, "no previous search");
            return;
        }
        $pat = $E->{last_search};
    }
    Rune::Core::set_last_search($E, $pat, -1);
    my $ok
      = Rune::Core::search_backward_from($E, $pat, start_before_cursor => 1);
    set_status($E, "not found") if !$ok;
    return;
}

sub prompt {
    my ($E, $prefix) = @_;
    my $buf = '';

    while (1) {
        set_status($E, $prefix . $buf, 999999);
        render($E);

        my $input = read_input_event($E);
        if (($input->{type} // '') eq 'paste') {
            my $txt = $input->{text} // '';
            $txt =~ s/\n+\z//;
            $txt =~ s/\n/ /g;
            $buf .= $txt;
            next;
        }

        my $k = $input->{key};
        if ($k eq '<ESC>') {
            $E->{status_msg}   = '';
            $E->{status_until} = 0;
            return undef;
        }
        if ($k eq '<ENTER>') {
            $E->{status_msg}   = '';
            $E->{status_until} = 0;
            return $buf;
        }
        if ($k eq '<BS>') {
            chop $buf if length($buf);
            next;
        }
        if (length($k) == 1 && ord($k) >= 32) {
            $buf .= $k;
            next;
        }

        # ignore anything else
    }
}

# ---- File I/O ----
sub load_file {
    my ($filename) = @_;
    return [''] if !$filename || $filename eq '';
    return [''] if !-e $filename;

    open my $fh, "<", $filename or return [''];
    my @lines;
    while (my $l = <$fh>) {
        $l =~ s/\r?\n\z//;
        push @lines, $l;
    }
    close $fh;
    @lines = ('') if !@lines;
    return \@lines;
}

sub save_file {
    my ($E) = @_;
    my $fn = $E->{filename};
    my $orig_mode;

    # If no filename was provided, prompt for one (like :w).
    # For safety, error if the file already exists.
    if (!$fn || $fn eq '') {
        my $name = prompt($E, "Write file: ");
        if (!defined($name) || $name eq '') {
            set_status($E, "cancelled");
            return 0;
        }
        if (-e $name) {
            set_status($E, "exists: $name");
            return 0;
        }
        $E->{filename} = $name;
        $fn = $name;
    }

    if (-e $fn) {
        my @st = stat($fn);
        if (!@st) {
            set_status($E, "stat failed: $!");
            return 0;
        }
        $orig_mode = $st[2] & 07777;
    }

    my $tmp = "$fn.$$\.tmp";
    my $fh;
    if (!open($fh, ">", $tmp)) {
        set_status($E, "open tmp failed: $!");
        return 0;
    }

    for my $i (0 .. $#{$E->{lines}}) {
        print $fh $E->{lines}[$i];
        print $fh "\n";
    }
    close($fh) or do { set_status($E, "close failed: $!"); return 0; };

    if (defined $orig_mode && !chmod $orig_mode, $tmp) {
        unlink $tmp;
        set_status($E, "chmod failed: $!");
        return 0;
    }

    if (!rename $tmp, $fn) {
        unlink $tmp;
        set_status($E, "rename failed: $!");
        return 0;
    }

    $E->{dirty} = 0;
    return 1;
}

# ---- Quit ----
sub try_quit {
    my ($E, $force) = @_;
    if ($force) {
        $E->{quit_all} = 1;
        $E->{quit}     = 1;
        return;
    }
    if ($E->{dirty}) {
        set_status($E, "modified; press Q to quit");
        return;
    }
    $E->{quit} = 1;
    return;
}

# Run app only when executed directly.
unless (caller) { exit RUNE::main(@ARGV) }
1;

__END__

=pod

=encoding UTF-8

=head1 NAME

rune (RUNE is Undeniably Not Emacs) - a tiny vi-ish terminal editor in one Perl file

=head1 SYNOPSIS

    # edit an existing file
    rune.pl path/to/file.txt

    # start at line 47
    rune.pl +47 path/to/file.txt

    # start at line 42, column 7
    rune.pl +42:7 path/to/file.txt

    # queue files; +LINE applies to the immediately following file
    rune.pl first.txt +12 second.txt +99:3 third.txt

    # enable a bottom REPL transcript pane
    rune.pl --repl 'perl -de0' scratch.pl

    # start with an empty buffer
    rune.pl

=head1 INSTALLATION

To install the terminal editor as C<rune> in C<~/bin>:

    make install

After that, run it from a terminal:

    rune path/to/file.txt

On macOS, rune can also be installed as a Finder/Open With application:

    make install-macapp

This builds C<dist/Rune.app>, copies it to C</Applications/Rune.app>, and
registers it with LaunchServices so it can appear in Finder's C<Open With>
menu for common text and code files. It does not make Rune the default app
for those file types.

To build or register the app without installing it into C</Applications>:

    make macapp
    make register-macapp

=head1 DESCRIPTION

C<rune> is a small, terminal-only, vi-inspired text editor. It is
intentionally minimalist:

=over

=item * NORMAL and INSERT modes

=item * Literal (non-regex) search with wraparound repeat

=item * Linewise yank/delete/paste and a simple charwise region

=item * Jump stack (C<Ctrl-O>) and a lightweight mark

=item * Multi-level undo/redo (with insert coalescing)

=item * Best-effort copying of yanks/deletes to the system clipboard

=back

When opening one or more files, you can pass C<+LINE> or C<+LINE:COL> before a
filename to place the cursor at a specific 1-based line and column. If
C<COL> is omitted, rune starts at column 1 on that line. The directive always
applies to the immediately following filename.

If multiple files are provided, rune opens them in argv order. A clean C<q>
closes the current file and advances to the next queued file. C<Q> or
C<Ctrl-Q> aborts the whole run immediately.

For example, to open the first literal match for C<needle> in C<file.txt> at
the matching line:

    grep -n -F -m1 'needle' file.txt \
      | cut -d: -f1 \
      | xargs -I{} rune.pl +{} file.txt

Or with C<ack>:

    ack -n -Q -m1 'needle' file.txt \
      | cut -d: -f1 \
      | xargs -I{} rune.pl +{} file.txt

To open at the matching line and column:

    ack --column -n -Q -m1 'needle' file.txt \
      | perl -ne 'print "+$1:$2\n" if /^(\d+):(\d+):/' \
      | xargs -I{} rune.pl {} file.txt

=head1 MODES

=head2 NORMAL

Default mode for navigation and commands.

=head2 INSERT

Text insertion. Press C<Esc> to return to NORMAL.

=head1 COMMANDS

The following commands are available.

=head2 Movement

=over

=item h j k l

Left / down / up / right.

=item Arrow keys

Also supported.

=item C<0>

Beginning of line.

=item $

End of line.

=item w / b

Next word / previous word (simple definition: C</\w/> word characters).

=item PageDown, Ctrl-F, Space

Page down.

=item PageUp, Ctrl-B, Backspace

Page up.

=item gg

Go to beginning of file.

=item G

Go to end of file.

=item Ctrl-O

Jump back to the previous stored jump location.

=item %

Jump to matching bracket. Supports C<()>, C<[]>, C<{}>, and C<< <> >>.
If a region is active, C<%> performs search/replace instead.

Note: bracket matching is naive and does not account for brackets inside
string literals or comments.

=back

=head2 Insert / change

=over

=item i

Enter INSERT before cursor.

=item a

Enter INSERT after cursor.

=item A

Go to end of line and enter INSERT.

=item o / O

Open a new line below / above and enter INSERT.

=item x

Delete character under cursor.

=item J

Join the current line with the line below, separated by a single space.
Leading whitespace on the second line is removed.

=item Meta-d

Delete word forward. Deletes from cursor to end of current word plus
trailing whitespace. Crosses line boundaries if at end of line.

=item Control-w

Delete word backward. Deletes from cursor back to start of current word
plus leading whitespace. Crosses line boundaries if at start of line.

=back

=head2 Undo / redo

=over

=item u

Undo the last change. Undo is multi-level.

=item Ctrl-R

Redo the most recently undone change.

Insert mode edits are coalesced so that a single insert "burst" is undone
in one step.

=back

=head2 Yank / delete / paste

All yank/delete operations also copy to the system clipboard (best effort).

=over

=item yy

Yank (copy) current line.

=item dd

Delete current line.

=item p

Paste below (linewise) or paste inserted text (charwise region yank).

=back

=head2 Marks, region selection, and region ops

C<rune> has a small, non-visual "region" selection that can be used to yank
or delete a span of text.

=over

=item m

Set a mark at the current position. Internally this pushes the jump stack
so the location can be used as a region anchor.

=item Ctrl-X Ctrl-X

Set the region from the last mark/jump location to the current cursor.

=item y

If a region is active, yank the region (charwise, may span lines).

=item d

If a region is active, delete the region (charwise, may span lines).

=item !

If a region is active, prompt for a shell command. The region text is piped
to the command's stdin, and the region is replaced with the command's stdout.
If the command fails, the region is replaced with stderr (use C<u> to undo).

=item %

If a region is active, prompt for a search string and replacement string.
All instances of the search string within the region are replaced.
Each replacement is a separate undo step.

=back

=head2 REPL pane

If C<--repl CMD> is provided, C<Ctrl-E> starts C<CMD> lazily in a PTY-backed
child process and shows a small transcript pane at the bottom of the screen.
The pane occupies about one third of the terminal height and never takes focus.

=over

=item Ctrl-E

Send the active region to the REPL if a region is active; otherwise send the
current line. A trailing newline is added if needed. The region is cleared
after a successful region send.

=back

=head2 Search

Search is literal (not a regex).

=over

=item /text

Search forward for C<text>.

=item ?text

Search backward for C<text>.

=item n

Repeat the last search in the same direction.

Repeat search wraps around the buffer automatically in both directions.

=back

=head2 Redraw

=over

=item R

Force a full screen redraw.

=back

=head2 Save / quit

=over

=item Ctrl-S

Save.

If no filename was provided at startup, rune prompts for a filename.
For safety, the save-as prompt refuses to overwrite an existing file.

=item q

Quit if unmodified. If multiple files were given on the command line, a clean
C<q> closes the current file and opens the next queued file.

=item Q or Ctrl-Q

Quit without checking modification state. If multiple files were given on the
command line, this aborts the whole queued run.

=back

=head1 CLIPBOARD

Whenever text is yanked or deleted, rune attempts to copy it to the system
clipboard using an external command:

=over

=item * macOS: C<pbcopy>

=item * Windows: C<clip>

=item * Wayland: C<wl-copy> (if available)

=item * X11: C<xclip> or C<xsel> (if available)

=back

If no suitable clipboard helper is found, clipboard copy is skipped.

=head1 FILE BEHAVIOR

C<rune> writes files by creating a temporary file in the same directory and
then renaming it into place.

=head1 KNOWN LIMITATIONS

=over

=item * No Ex command language, scripting, macros, registers, or visual painting.

=item * Horizontal scrolling is char-based; tabs are only expanded when not scrolled horizontally.

=item * No syntax highlighting.

=item * Word motions are intentionally simple.

=back

=head1 EXIT STATUS

Exits with 0 on normal exit. Non-zero exit codes may be used for fatal
startup errors.

=head1 AUTHOR

Rich Loveland L<mailto:r@rmloveland.com>

=head1 LICENSE

This program is free software; you can redistribute it and/or modify it
under the same terms as Perl itself.

=cut
