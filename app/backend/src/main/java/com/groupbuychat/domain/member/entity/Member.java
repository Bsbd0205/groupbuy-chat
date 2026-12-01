package com.groupbuychat.domain.member.entity;

import com.groupbuychat.global.jpa.BaseEntity;
import jakarta.persistence.*;
import lombok.*;

/**
 * 회원 (채팅·공동구매에 필요한 최소 정보만 보관)
 */
@Entity
@Getter
@Builder
@NoArgsConstructor
@AllArgsConstructor
public class Member extends BaseEntity {
    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(nullable = false, unique = true)
    private String email;

    @Column(nullable = false)
    private String password;

    @Column(nullable = false, unique = true)
    private String nickname;
}
