package com.groupbuychat.domain.member.controller;

import com.groupbuychat.domain.member.dto.AuthDtos.LoginRequest;
import com.groupbuychat.domain.member.dto.AuthDtos.LoginResponse;
import com.groupbuychat.domain.member.dto.AuthDtos.MemberResponse;
import com.groupbuychat.domain.member.dto.AuthDtos.SignupRequest;
import com.groupbuychat.domain.member.entity.Member;
import com.groupbuychat.domain.member.service.MemberService;
import com.groupbuychat.global.exception.ServiceException;
import com.groupbuychat.global.rsData.RsData;
import com.groupbuychat.global.security.Rq;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/v1/auth")
@RequiredArgsConstructor
public class AuthController {
    private final MemberService memberService;
    private final Rq rq;

    @PostMapping("/signup")
    @ResponseStatus(HttpStatus.CREATED)
    public RsData<MemberResponse> signup(@Valid @RequestBody SignupRequest req) {
        Member m = memberService.join(req);
        return new RsData<>("201-1", "회원가입 완료", new MemberResponse(m.getId(), m.getEmail(), m.getNickname()));
    }

    @PostMapping("/login")
    public RsData<LoginResponse> login(@Valid @RequestBody LoginRequest req) {
        return new RsData<>("200-1", "로그인 성공", memberService.login(req.email(), req.password()));
    }

    @GetMapping("/me")
    public RsData<MemberResponse> me() {
        Member actor = rq.getActor();
        if (actor == null) throw new ServiceException("401-1", "로그인이 필요합니다.");
        return new RsData<>("200-1", "OK", new MemberResponse(actor.getId(), actor.getEmail(), actor.getNickname()));
    }
}
