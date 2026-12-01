package com.groupbuychat.global.storage;

import com.groupbuychat.global.jpa.BaseEntity;
import jakarta.persistence.*;
import lombok.*;

@Entity
@Getter
@Builder
@NoArgsConstructor
@AllArgsConstructor
public class FileEntity extends BaseEntity {
    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    /** 원본 파일명 */
    @Column(nullable = false)
    private String fileName;

    /** 클라이언트가 접근할 URL (예: /files/group-buying/uuid.jpg) */
    @Column(nullable = false)
    private String imgUrl;
}
