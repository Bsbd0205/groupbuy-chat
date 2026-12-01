package com.groupbuychat.domain.member.service;

import com.groupbuychat.domain.member.dto.AuthDtos.LoginResponse;
import com.groupbuychat.domain.member.dto.AuthDtos.SignupRequest;
import com.groupbuychat.domain.member.entity.Member;
import com.groupbuychat.domain.member.repository.MemberRepository;
import com.groupbuychat.global.exception.ServiceException;
import com.groupbuychat.global.security.JwtProvider;
import lombok.RequiredArgsConstructor;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.Map;
import java.util.Optional;

@Service
@RequiredArgsConstructor
@Transactional(readOnly = true)
public class MemberService {
    private final MemberRepository memberRepository;
    private final PasswordEncoder passwordEncoder;
    private final JwtProvider jwtProvider;

    @Transactional
    public Member join(SignupRequest req) {
        if (memberRepository.existsByEmail(req.email())) {
            throw new ServiceException("409-1", "이미 가입된 이메일입니다.");
        }
        if (memberRepository.existsByNickname(req.nickname())) {
            throw new ServiceException("409-2", "이미 사용 중인 닉네임입니다.");
        }
        return memberRepository.save(Member.builder()
                .email(req.email())
                .password(passwordEncoder.encode(req.password()))
                .nickname(req.nickname())
                .build());
    }

    public LoginResponse login(String email, String password) {
        Member member = memberRepository.findByEmail(email)
                .filter(m -> passwordEncoder.matches(password, m.getPassword()))
                .orElseThrow(() -> new ServiceException("401-1", "이메일 또는 비밀번호가 올바르지 않습니다."));
        return new LoginResponse(member.getId(), member.getEmail(), member.getNickname(), genAccessToken(member));
    }

    public String genAccessToken(Member member) {
        return jwtProvider.generate(Map.of(
                "id", member.getId(),
                "email", member.getEmail(),
                "nickname", member.getNickname()));
    }

    /** JWT 검증 후 {id, email, nickname} 반환. 유효하지 않으면 null (WebSocketConfig 에서도 사용) */
    public Map<String, Object> payload(String accessToken) {
        Map<String, Object> claims = jwtProvider.parse(accessToken);
        if (claims == null) return null;
        return Map.of(
                "id", ((Number) claims.get("id")).longValue(),
                "email", claims.get("email"),
                "nickname", claims.get("nickname"));
    }

    public Optional<Member> findById(Long id) {
        return memberRepository.findById(id);
    }
}
