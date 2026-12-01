package com.groupbuychat.global.security;

import com.groupbuychat.domain.member.service.MemberService;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.util.Map;

/**
 * Authorization: Bearer {accessToken} 헤더가 있으면 검증해 SecurityContext 에 사용자 정보를 넣습니다.
 * 토큰이 없거나 잘못되면 익명으로 통과시키고, 인가는 SecurityConfig / 컨트롤러(rq.getActor())가 판단합니다.
 */
@RequiredArgsConstructor
public class JwtAuthenticationFilter extends OncePerRequestFilter {
    private final MemberService memberService;

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        String header = request.getHeader("Authorization");
        if (header != null && header.startsWith("Bearer ")) {
            Map<String, Object> p = memberService.payload(header.substring(7));
            if (p != null) {
                SecurityUser user = new SecurityUser((Long) p.get("id"), (String) p.get("email"), (String) p.get("nickname"));
                SecurityContextHolder.getContext().setAuthentication(
                        new UsernamePasswordAuthenticationToken(user, null, user.getAuthorities()));
            }
        }
        chain.doFilter(request, response);
    }
}
