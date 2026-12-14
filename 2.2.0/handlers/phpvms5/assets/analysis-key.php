<?php
// The public half of the key smartCARS signs flight analyses with (the key phpVMS 7 bundles). It can only
// verify a signature, never make one, so shipping it is safe. A list, so a new key can ship before the old one is retired.
const ANALYSIS_PUBLIC_KEYS = array(
    "-----BEGIN PUBLIC KEY-----\n"
    . "MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAuPYA7/6eAVajCDC7FxR4\n"
    . "O/yVhNIb3/F4greVIU80GDmgbjnx6v8194jvzTTDOdxK+Ug5hJweYmAS2iu61lgX\n"
    . "+PzQQU6tQsvwdMnEIYlJ5GWA4HdjqzNcmh95BuYEpLUAcgeB9cvkR+9TB6dqoR9D\n"
    . "dZdtM5ISzn0vhS+n92Of1nUitvjzbMholrl2EVRnIYFAX3c1XPu/kbuTCYSMNZeU\n"
    . "WFyKqEpqeX4bS8KrzePEawB7CIoki8UVorDushB+dJP/1x3OhChvafVKJvE4zwfm\n"
    . "VsKZWA1iNZ+R4116sQMlAz8CwYfigSJak4bOh6qjXxiZZRwMLEyDPh+U8Pr7DIuO\n"
    . "YSKUB4DQgjXiyT6v5IZU3WRYDZcMDn4tDgh3Z4oYZBt2EYVVGDfc1X0PQAXvrA86\n"
    . "D1RqLV8nOauBnipogQu2gOMbX4ZwvTmXFgjrBCPUcEyqJXe4f2VI6ir5yOKwlUrA\n"
    . "F0wCxQd+M7p81vhfFLFu2Ik6t/0xjmb0dUCMBnPEseq9AgMBAAE=\n"
    . "-----END PUBLIC KEY-----\n",
);
