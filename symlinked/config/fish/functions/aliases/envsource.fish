function envsource
    # Builtins only: this runs on every shell start, and `cat` is aliased to bat.
    for line in (for file in $argv; string match -rv -- '^#|^\s*$' <$file; end)
        set item (string split -m 1 '=' $line)
        # Blank values are .env.template placeholders (KEY=); exporting them
        # empty would mask a value set elsewhere, so leave the variable alone.
        if test -z "$item[2]"
            continue
        end
        set -gx $item[1] $item[2]
    end
end
