function fish_prompt
    if [ (whoami) = root ]
        echo (prompt_pwd -D 2) '# '
    else
        echo (prompt_pwd -D 2) '$ '
    end
end
