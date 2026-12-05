function fish_prompt
    set_color 8a8a8a
    echo -n (prompt_pwd)
    set_color e4e4e4
    echo -n ' ) '
    set_color normal
end
