package com.groupbuychat;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.autoconfigure.security.servlet.UserDetailsServiceAutoConfiguration;
import org.springframework.data.jpa.repository.config.EnableJpaAuditing;

// JWT 만 사용하므로 기본 사용자·임시 비밀번호 자동 생성을 끕니다 (로그에 비밀번호가 찍히지 않도록)
@SpringBootApplication(exclude = UserDetailsServiceAutoConfiguration.class)
@EnableJpaAuditing
public class GroupBuyChatApplication {
    public static void main(String[] args) {
        SpringApplication.run(GroupBuyChatApplication.class, args);
    }
}
