package com.groupbuychat.global.security;

import com.groupbuychat.domain.member.entity.Member;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;

/**
 * 현재 요청의 로그인 사용자(actor)를 꺼내는 헬퍼. 채팅·공동구매 컨트롤러에서 rq.getActor() 로 사용합니다.
 */
@Component
public class Rq {
    public Member getActor() {
        Authentication auth = SecurityContextHolder.getContext().getAuthentication();
        if (auth == null || !(auth.getPrincipal() instanceof SecurityUser user)) return null;
        return Member.builder()
                .id(user.getId())
                .email(user.getUsername())
                .nickname(user.getNickname())
                .build();
    }
}
