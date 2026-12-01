package com.groupbuychat.global.security;

import lombok.Getter;
import org.springframework.security.core.userdetails.User;

import java.util.List;

@Getter
public class SecurityUser extends User {
    private final long id;
    private final String nickname;

    public SecurityUser(long id, String email, String nickname) {
        super(email, "", List.of());
        this.id = id;
        this.nickname = nickname;
    }
}
